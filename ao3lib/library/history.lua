local Persistent = require("ao3lib.core.persistent")
local logger = require("ao3lib.core.logger")
local lfs = require("libs/libkoreader-lfs")

local DownloadedFanfics = {}

local history_file_path, legacy_path
local load_error, migrating = nil, false
local downloaded_fanfics = {}
local revision = 0
local progress_reads, full_reads = 0, 0
local progress_ms, full_ms = 0, 0
local progress_dirty, save_scheduled, worker
local waiters = {}
local startBackgroundSave
local loaded_stamp, recheck
local function historyStamp(path)
    local s, err, code = lfs.attributes(path)
    if not s then
        if (code and code ~= 2) or (not code and err and not err:find("No such file", 1, true)) then return nil, err end
        return "missing"
    end
    return table.concat({ s.size or 0, s.modification or 0, s.change or 0, s.ino or 0 }, ":")
end

function DownloadedFanfics.metrics()
    local count = 0
    for __ in pairs(downloaded_fanfics) do
        count = count + 1
    end
    return {
        loaded = loaded_stamp ~= nil,
        count = count,
        failed = load_error ~= nil,
        migrating = migrating,
        progress_reads = progress_reads,
        full_reads = full_reads,
        dirty = progress_dirty,
        saving = worker ~= nil,
    }
end

-- Snapshot counters around synchronous batches only. Loading and decoding
-- have separate timings so they do not inflate the first lookup.
function DownloadedFanfics.profileLookups()
    if not logger.isPerformance() then return end
    local progress, full, summary_time, copy_time = progress_reads, full_reads, progress_ms, full_ms
    return function(label)
        logger.perf(
            "%s lookups: progress=%d progress_ms=%.2f full=%d full_ms=%.2f",
            label,
            progress_reads - progress,
            progress_ms - summary_time,
            full_reads - full,
            full_ms - copy_time
        )
    end
end

function DownloadedFanfics.revision()
    return revision
end

local deepcopy = require("ao3lib.core.table").deepCopy

local Fields = require("ao3lib.library.fields")

-- Reader and FileManager share this module. Check for external changes
-- on the next access, without statting the file for every book in a card.
function DownloadedFanfics.recheckOnAccess()
    recheck = true
end

-- Revision checks and clean flushes must not read the history file.
local function ensureLoaded()
    if recheck or not loaded_stamp then DownloadedFanfics.load() end
end

-- Honor a pending Reader/FileManager handoff before comparing view revisions.
function DownloadedFanfics.progressRevision()
    if recheck then DownloadedFanfics.load() end
    return revision
end

local function writeHistory(destination, temporary)
    if load_error then return nil, load_error end
    return require("ao3lib.library.history_store").write(downloaded_fanfics, destination, temporary, migrating)
end

local function published()
    progress_dirty = false
    loaded_stamp = historyStamp(history_file_path)
    if migrating then logger.info("AO3 history migrated to binary. Original JSON retained.") end
    migrating = false
end

local function completeWaiters(ok, err)
    local pending = waiters
    waiters = {}
    for _, callback in ipairs(pending) do
        local called, why = pcall(callback, ok, err)
        if not called then logger.warn("AO3 history save callback failed:", why) end
    end
end
local function reportFailure(err)
    logger.warn("AO3 history could not be saved:", err)
    pcall(function()
        local UI = require("ui/uimanager")
        local _ = require("gettext")
        local T = require("ffi/util").template
        if UI.show then
            UI:show(require("ui/widget/infomessage"):new({
                text = T(
                    _(
                        "Could not save AO3 reading history: %1\n\nChanges remain in memory and will be retried when settings are saved."
                    ),
                    tostring(err)
                ),
            }))
        end
    end)
end

-- Explicit shutdown and recovery checkpoints remain synchronous. An older
-- worker can only publish through the parent, which checks its revision.
function DownloadedFanfics.save()
    ensureLoaded()
    revision = revision + 1
    if save_scheduled then
        require("ui/uimanager"):unschedule(startBackgroundSave)
        save_scheduled = false
    end
    local ok, err = writeHistory(history_file_path, history_file_path .. ".tmp")
    if ok then
        published()
    else
        progress_dirty = true
    end
    completeWaiters(ok, err)
    return ok, err
end

local function scheduleSave()
    if save_scheduled or worker then return end
    save_scheduled = true
    -- Let the page paint before forking. Encoding and writing run in the child,
    -- rather than merely moving the same blocking write to a later UI callback.
    require("ui/uimanager"):scheduleIn(0.25, startBackgroundSave)
end

startBackgroundSave = function()
    save_scheduled = false
    if not progress_dirty or worker then return end
    if load_error then
        completeWaiters(nil, load_error)
        return
    end
    local UI = require("ui/uimanager")
    local ffiutil = require("ffi/util")
    if not ffiutil.runInSubProcess or not ffiutil.isSubProcessDone then
        local err = "Background history saving is unavailable"
        reportFailure(err)
        completeWaiters(nil, err)
        return
    end
    local reservation, err = require("ao3lib.core.tempfile").reserve(history_file_path .. ".async-")
    if not reservation then
        reportFailure(err)
        completeWaiters(nil, err)
        return
    end
    local ready = reservation .. ".ready"
    local temporary = reservation .. ".tmp"
    local snapshot_revision = revision
    local ok, pid = pcall(ffiutil.runInSubProcess, function()
        -- Fork supplies a consistent copy-on-write snapshot of history. The
        -- child never touches the canonical history or another worker's file.
        local saved, err = writeHistory(ready, temporary)
        if not saved then logger.warn("AO3 background history save failed:", err) end
        return saved
    end)
    if not ok or not pid then
        os.remove(reservation)
        os.remove(ready)
        os.remove(temporary)
        local err = pid or "Could not start the background history worker"
        reportFailure(err)
        completeWaiters(nil, err)
        return
    end
    local job = { pid = pid, revision = snapshot_revision }
    worker = job
    local function collect()
        if not ffiutil.isSubProcessDone(job.pid) then
            UI:scheduleIn(0.1, collect)
            return
        end
        worker = nil
        if job.revision == revision then
            local saved, err = os.rename(ready, history_file_path)
            if saved then
                published()
                completeWaiters(true)
            else
                reportFailure(err)
                completeWaiters(nil, err)
            end
        end
        os.remove(reservation)
        os.remove(ready)
        os.remove(temporary)
        if progress_dirty and job.revision ~= revision then scheduleSave() end
    end
    UI:scheduleIn(0.1, collect)
end

function DownloadedFanfics.flushPending()
    if progress_dirty then return DownloadedFanfics.save() end
    return true
end

-- Queue a snapshot without serializing history on the event loop.
function DownloadedFanfics.saveAsync(callback)
    if not progress_dirty then
        if callback then callback(true) end
        return true
    end
    if callback then waiters[#waiters + 1] = callback end
    scheduleSave()
    return true
end

-- Updates wait for persistence before moving an EPUB, without blocking UI.
function DownloadedFanfics.awaitSave()
    if not progress_dirty then return true end
    local co = coroutine.running()
    if not co then return DownloadedFanfics.save() end
    local waiting, completed, result, err = false, false, nil, nil
    DownloadedFanfics.saveAsync(function(ok, why)
        if waiting then
            local resumed, resume_err = coroutine.resume(co, ok, why)
            if not resumed then logger.warn("AO3 history continuation failed:", resume_err) end
        else
            completed = true
            result = ok
            err = why
        end
    end)
    if completed then return result, err end
    waiting = true
    return coroutine.yield()
end

local function changed(schedule)
    revision = revision + 1
    progress_dirty = true
    if schedule then scheduleSave() end
end

function DownloadedFanfics.migrateDownloadsToV1()
    DownloadedFanfics.load()

    local new_fanfics_set = {}

    for __, fanfic in pairs(downloaded_fanfics) do
        new_fanfics_set[fanfic.id] = fanfic
    end

    downloaded_fanfics = new_fanfics_set

    DownloadedFanfics.save()
end

local function failedLoad(err)
    -- Never replace a damaged or newer binary with the stale JSON backup.
    load_error = err or "Unreadable history"
    logger.err("Failed to load work history:", load_error)
    pcall(function()
        require("ui/uimanager"):show(require("ui/widget/infomessage"):new({
            text = require("gettext")(
                "AO3 history could not be loaded. Saving is disabled to protect your data. Check your history files and restart KOReader."
            ),
        }))
    end)
    return nil, load_error
end

function DownloadedFanfics.load()
    recheck = false
    if progress_dirty or load_error then return end
    history_file_path = history_file_path or Persistent.path("fanfic_history.bin")
    local stamp, err = historyStamp(history_file_path)
    if not stamp then return failedLoad(err) end
    local legacy = stamp == "missing"
    if legacy then
        legacy_path = legacy_path or Persistent.path("fanfic_history.json")
        stamp, err = historyStamp(legacy_path)
        if not stamp then return failedLoad(err) end
        if stamp == "missing" then
            loaded_stamp = stamp
            return
        end
    elseif stamp == loaded_stamp then
        return
    end

    local history, why =
        require("ao3lib.library.history_store").read(legacy and legacy_path or history_file_path, legacy)
    if not history then return failedLoad(why) end
    downloaded_fanfics = history
    loaded_stamp = stamp
    if legacy then
        -- Coalesce changes made during migration with the revision-checked save.
        migrating = true
        changed(true)
    else
        revision = revision + 1
    end
    logger.dbg("Work history loaded successfully.")
end

-- Get all downloaded fanfics
function DownloadedFanfics.getAll()
    ensureLoaded()
    return deepcopy(downloaded_fanfics)
end

-- Saved state only; callers must establish file identity separately.
function DownloadedFanfics.get(fanficId)
    ensureLoaded()
    full_reads = full_reads + 1
    local started = logger.isPerformance() and logger.nowMs()
    local work = deepcopy(downloaded_fanfics[tostring(fanficId)])
    if started then full_ms = full_ms + (logger.nowMs() - started) end
    return work
end

-- List and shelf lookups only need scalars. The EPUB's current chapter
-- count can differ from the stored map after an external update.
function DownloadedFanfics.getProgress(fanficId, count)
    ensureLoaded()
    progress_reads = progress_reads + 1
    local started = logger.isPerformance() and logger.nowMs()
    local work = downloaded_fanfics[tostring(fanficId)]
    if not work then
        if started then progress_ms = progress_ms + (logger.nowMs() - started) end
        return
    end
    local summary = { path = work.path, read = work.read, last_accessed = work.last_accessed }
    local chapters = work.chapter_data
    if type(chapters) == "table" and #chapters > 0 then
        local total, read = count or #chapters, 0
        for i = 1, math.min(total, #chapters) do
            if chapters[i] and chapters[i].read then read = read + 1 end
        end
        summary.chapters_read, summary.total = read, total
    end
    if started then progress_ms = progress_ms + (logger.nowMs() - started) end
    return summary
end

-- Identity has already been verified from the EPUB. History contributes
-- reading progress and richer online metadata, never identity.
function DownloadedFanfics.rememberLocal(work, defer_save)
    ensureLoaded()
    local id = tostring(work.id)
    local current = downloaded_fanfics[id]
    local merged = current and deepcopy(current) or deepcopy(work)
    local changed = not current or current.path ~= work.path
    for key, value in pairs(work) do
        if merged[key] == nil or merged[key] == "" then
            merged[key] = deepcopy(value)
            changed = true
        end
    end
    -- Older downloads stored a comma-joined display string as one tag. The
    -- EPUB's individual links preserve tag boundaries, including commas in a
    -- tag's own name; use them when no exact online tag list was saved.
    if
        type(work.tags) == "table"
        and #work.tags > 0
        and (type(merged.tag_names) ~= "table" or #merged.tag_names == 0)
    then
        merged.tag_names = deepcopy(work.tags)
        changed = true
    end
    -- Empty saved metadata must not hide warnings available in the EPUB.
    -- Keep AO3's deliberately hidden warnings hidden until the user reveals them.
    if
        not merged.warnings_hidden
        and type(work.warnings) == "table"
        and #work.warnings > 0
        and type(merged.warnings) == "table"
        and #merged.warnings == 0
    then
        merged.warnings = deepcopy(work.warnings)
        changed = true
    end
    merged.id, merged.path = id, work.path
    merged.chapter_data = merged.chapter_data or {}
    downloaded_fanfics[id] = merged
    if changed then
        revision = revision + 1
        progress_dirty = true
        if not defer_save then scheduleSave() end
    end
    return deepcopy(merged), changed
end

-- Add a new fanfic to the downloaded list
function DownloadedFanfics.add(fanfic)
    ensureLoaded()
    Fields.normalize(fanfic, { "fandoms", "relationships", "characters", "tags" })
    downloaded_fanfics[tostring(fanfic.id)] = fanfic
    changed(true)
    return true
end

-- Update an existing fanfic in the downloaded list
function DownloadedFanfics.update(fanfic, notSave)
    ensureLoaded()
    Fields.normalize(fanfic, { "fandoms", "relationships", "characters", "tags" })
    downloaded_fanfics[tostring(fanfic.id)] = fanfic
    changed(not notSave)
    return true
end

-- Delete a fanfic from the downloaded list
function DownloadedFanfics.delete(fanficId)
    ensureLoaded()
    if not downloaded_fanfics[tostring(fanficId)] then return false end
    downloaded_fanfics[tostring(fanficId)] = nil
    changed(true)
    return true
end

function DownloadedFanfics.markChapterAsRead(fanficId, chapter_id)
    ensureLoaded()
    local work = downloaded_fanfics[tostring(fanficId)]
    if not work or not work.chapter_data or not work.chapter_data[chapter_id] then return nil end
    if not work.chapter_data[chapter_id].read then
        work.chapter_data[chapter_id].read = true
        revision = revision + 1
        progress_dirty = true
        scheduleSave()
    end
    return true
end

function DownloadedFanfics.markWorkAsRead(fanficId)
    ensureLoaded()
    local work = downloaded_fanfics[tostring(fanficId)]
    if not work then return nil end
    if not work.read then
        work.read = true
        revision = revision + 1
        progress_dirty = true
        scheduleSave()
    end
    return true
end

function DownloadedFanfics.checkIfStored(fanficId)
    ensureLoaded()
    local work = downloaded_fanfics[tostring(fanficId)]
    if not work then return end
    local epub = require("ao3lib.library.epub").read(work.path)
    if epub and tostring(epub.id) == tostring(fanficId) then return work end
end

function DownloadedFanfics.relocate(id, oldPath, newPath, defer_save)
    ensureLoaded()
    local work = downloaded_fanfics[tostring(id)]
    if not work or (work.path ~= oldPath and work.path ~= newPath) then
        return nil, "AO3 record changed since preview"
    end
    if work.path ~= newPath then
        work.path = newPath
        changed(not defer_save)
    end
    return true
end

return DownloadedFanfics
