local lfs = require("libs/libkoreader-lfs")
local ffiUtil = require("ffi/util")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local Epub = require("ao3lib.library.epub")
local DownloadedFanfics = require("ao3lib.library.history")
local Background = require("ao3lib.ao3.background")
local logger = require("ao3lib.core.logger")
local M = {}
local WALK_BUDGET = time.ms(25)
-- Bound worker results and the work of importing them on the UI thread.
local MAX_UNCACHED = 20

-- Walk in small batches so a first scan of a large library can be cancelled.
-- Cache lookups include size/mtime, so later scans only reopen changed EPUBs.
function M.scan(roots, done, cancelled, options)
    options = options or {}
    local borrow = options.read_only and options.borrow_metadata
    local stack, seen, found, errors = {}, {}, {}, {}
    local now = time.monotonic
    local started = logger.isDebug() and now()
    local active, waiting, batches, epubs, queued = 0, 0, 0, 0, 0
    local profiling = logger.isPerformance()
    local report = profiling and Epub.profile and Epub.profile("discovery")
    local scheduled_at, scheduled, longest_gap, longest_batch, importing = started, 0, 0, 0, 0
    local stopped = false
    local function invalid()
        return stopped or (cancelled and cancelled())
    end
    local function progress()
        if options.progress and not invalid() then options.progress(found) end
    end
    local function closeDirectories()
        for _, frame in ipairs(stack) do
            if frame.handle then pcall(function()
                frame.handle:close()
            end) end
        end
    end
    local function push(path)
        if type(path) ~= "string" or path == "" then return end
        path = ffiUtil.realpath(path) or path
        if seen[path] then return end
        if lfs.attributes(path, "mode") ~= "directory" then
            errors[#errors + 1] = "Cannot read directory: " .. path
            return
        end
        seen[path] = true
        local ok, iter, handle = pcall(lfs.dir, path)
        if ok then
            stack[#stack + 1] = { path = path, iter = iter, handle = handle }
        else
            errors[#errors + 1] = "Cannot read directory: " .. path
        end
    end
    for i = #roots, 1, -1 do
        push(roots[i])
    end
    local step
    local function schedule(delay)
        if profiling then scheduled_at = now() end
        UIManager:scheduleIn(delay, step)
    end
    local function finish(err)
        if started then
            local elapsed = now() - started
            -- Other time includes UI scheduling, progress callbacks and importing worker results.
            logger.dbg(
                string.format(
                    "AO3 discovery: batches=%d epubs=%d queued=%d total=%dms walk=%dms worker_wait=%dms other=%dms",
                    batches,
                    epubs,
                    queued,
                    time.to_ms(elapsed),
                    time.to_ms(active),
                    time.to_ms(waiting),
                    time.to_ms(elapsed - active - waiting)
                )
            )
            if profiling then
                if report then report() end
                logger.perf(
                    "discovery: batches=%d epubs=%d total_ms=%d walk_ms=%d max_batch_ms=%d scheduled_wait_ms=%d max_wait_ms=%d worker_wait_ms=%d import_ms=%d",
                    batches,
                    epubs,
                    time.to_ms(elapsed),
                    time.to_ms(active),
                    time.to_ms(longest_batch),
                    time.to_ms(scheduled),
                    time.to_ms(longest_gap),
                    time.to_ms(waiting),
                    time.to_ms(importing)
                )
            end
        end
        closeDirectories()
        if invalid() then
            Epub.flushAsync()
            return
        end
        if not err and #errors > 0 then err = table.concat(errors, "; ") end
        local cache = package.loaded["ao3lib.library.local_cache"]
        if not err and not options.skip_merge and cache and cache.merge then cache.merge(roots, found, borrow) end
        if options.read_only then
            Epub.flushAsync()
            done(found, err)
            return
        end
        local works, changed = {}, false
        for id, work in pairs(found) do
            local merged, updated = DownloadedFanfics.rememberLocal(work, true)
            works[id], changed = merged, changed or updated
        end
        if changed then DownloadedFanfics.saveAsync() end
        Epub.flushAsync()
        done(works, err)
    end
    step = function()
        if invalid() then
            closeDirectories()
            Epub.flushAsync()
            return
        end
        local batch_start = now()
        if profiling then
            local gap = batch_start - scheduled_at
            scheduled = scheduled + gap
            longest_gap = math.max(longest_gap, gap)
        end
        local deadline = batch_start + WALK_BUDGET
        local uncached = {}
        repeat
            local frame = stack[#stack]
            if not frame then break end
            local ok, name = pcall(frame.iter, frame.handle)
            if not ok or not name then
                if not ok then
                    errors[#errors + 1] = "Cannot read directory: " .. frame.path
                    if frame.handle then
                        pcall(function()
                            frame.handle:close()
                        end)
                    end
                end
                table.remove(stack)
            elseif name ~= "." and name ~= ".." then
                local path = frame.path .. "/" .. name
                local stat = lfs.symlinkattributes(path)
                if stat and stat.mode == "directory" then
                    if name:sub(1, 1) ~= "." and not name:match("%.sdr$") then push(path) end
                elseif stat and (stat.mode == "file" or stat.mode == "link") and name:lower():match("%.epub$") then
                    -- A link's own attributes cannot validate its target.
                    local file_stat = stat.mode == "file" and stat or nil
                    if started then epubs = epubs + 1 end
                    if Background.available() then
                        local work, known = Epub.cached(path, file_stat, borrow)
                        if work and not found[work.id] then found[work.id] = work end
                        if not known then uncached[#uncached + 1] = path end
                    else
                        local read_ok, work = pcall(Epub.read, path, file_stat, borrow)
                        if read_ok and work and not found[work.id] then found[work.id] = work end
                    end
                end
            end
        until #uncached >= MAX_UNCACHED or now() >= deadline
        if started then
            batches = batches + 1
            local duration = now() - batch_start
            active = active + duration
            if profiling then longest_batch = math.max(longest_batch, duration) end
            queued = queued + #uncached
        end
        if #stack == 0 and #uncached == 0 then
            finish()
            return
        end
        progress()
        if #uncached > 0 then
            local submitted = started and now()
            Background.run(function()
                local inspected = profiling and Epub.profile and Epub.profile("inspect")
                local entries = {}
                for _, path in ipairs(uncached) do
                    local entry = Epub.inspect(path)
                    if entry then entries[#entries + 1] = entry end
                end
                if inspected then inspected() end
                return entries
            end, function(entries, err)
                if started then waiting = waiting + (now() - submitted) end
                if invalid() or Background.isCancelled(err) then
                    closeDirectories()
                    return
                end
                if not entries then
                    finish(tostring(err))
                    return
                end
                local import_start = profiling and now()
                for _, entry in ipairs(entries) do
                    local work = Epub.accept(entry, borrow)
                    if work and not found[work.id] then found[work.id] = work end
                end
                if profiling then importing = importing + (now() - import_start) end
                progress()
                schedule(0.01)
            end, {
                valid = function()
                    return not invalid()
                end,
            })
        else
            schedule(0.01)
        end
    end
    schedule(0)
    return {
        cancel = function()
            stopped = true
            closeDirectories()
        end,
    }
end

return M
