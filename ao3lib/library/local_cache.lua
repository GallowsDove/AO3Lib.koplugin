-- Session snapshot shared by local-library screens. The persistent EPUB cache
-- is loaded in a worker so opening a screen never parses it on the UI thread.
local Roots = require("ao3lib.library.roots")
local M = {}
local snapshot, signature, shared
local revision = 0
local function accessible(root)
    return require("libs/libkoreader-lfs").attributes(root, "mode") == "directory"
end
local function copy(works)
    local out = {}
    for id, work in pairs(works or {}) do
        out[tostring(type(work) == "table" and work.id or id)] = work
    end
    return out
end
function M.revision()
    return revision
end
function M.metrics()
    local count = 0
    for __ in pairs(snapshot or {}) do
        count = count + 1
    end
    return { loaded = snapshot ~= nil, count = count }
end
function M.get(roots)
    if not snapshot or signature ~= Roots.signature(roots) then return end
    -- Shelf scans only read metadata. Detach once when a mutable library
    -- screen actually requests the snapshot, never during startup discovery.
    if shared then
        local logger = require("ao3lib.core.logger")
        local started = logger.isPerformance() and logger.nowMs()
        local deepCopy = require("util").tableDeepCopy
        for id, work in pairs(snapshot) do
            snapshot[id] = deepCopy(work)
        end
        shared = false
        if started then logger.perf("library snapshot: detach_ms=%.2f", logger.nowMs() - started) end
    end
    return copy(snapshot)
end
function M.put(roots, works)
    signature, snapshot, shared = Roots.signature(roots), copy(works), false
    M.active_roots = {}
    for i, root in ipairs(roots or {}) do
        M.active_roots[i] = root
    end
    revision = revision + 1
end
function M.remove(roots, id)
    if signature == Roots.signature(roots) and snapshot then
        snapshot[tostring(id)] = nil
        revision = revision + 1
    end
end
-- Only filesystem changes invalidate an in-flight manual scan. Cache loads
-- and merges also bump revision, but do not change the files being scanned.
local file_revision = 0
function M.fileRevision()
    return file_revision
end
function M.libraryChanged()
    file_revision = file_revision + 1
    local sources = package.loaded["ao3lib.bookshelf.sources"]
    if sources then sources.libraryChanged() end
end
function M.removePath(path)
    if snapshot then
        for id, work in pairs(snapshot) do
            if work.path == path then snapshot[id] = nil end
        end
    end
    revision = revision + 1
    require("ao3lib.library.epub").invalidate(path, true)
    M.libraryChanged()
end
-- A folder-delete notification can contain books absent from the session
-- snapshot. Consult the persistent EPUB index too, and verify each file.
function M.removeMissingUnder(folder)
    if type(folder) ~= "string" or folder == "" then return end
    local roots = { folder }
    local candidates = {}
    if snapshot then
        for _, work in pairs(snapshot) do
            if Roots.contains(roots, work.path) then candidates[work.path] = true end
        end
    end
    local Epub = require("ao3lib.library.epub")
    for _, work in pairs(Epub.indexWorks(roots)) do
        candidates[work.path] = true
    end
    local lfs = require("libs/libkoreader-lfs")
    for path in pairs(candidates) do
        local stat, err, code = lfs.attributes(path)
        if not stat and (code == 2 or (type(err) == "string" and err:find("No such file", 1, true))) then
            M.removePath(path)
        end
    end
end
function M.merge(roots, works, borrowed)
    if not snapshot then
        M.put(roots, works)
        shared = borrowed
        return
    end
    if signature ~= Roots.signature(roots) then return end
    shared = shared or borrowed
    for id, work in pairs(copy(works)) do
        snapshot[id] = work
    end
    revision = revision + 1
end
function M.index(path, done)
    M.libraryChanged()
    local Background = require("ao3lib.ao3.background")
    if not Background.available() then return end
    return Background.run(function()
        return require("ao3lib.library.epub").inspect(path)
    end, function(entry, err)
        if not entry then
            local ok, logger = pcall(require, "ao3lib.core.logger")
            if ok and logger.warn then
                logger.warn("AO3 index could not read downloaded EPUB:", tostring(err or path))
            end
            return
        end
        local work = require("ao3lib.library.epub").accept(entry)
        if not work then return end
        if snapshot then
            for id, old in pairs(snapshot) do
                if old.path == path then snapshot[id] = nil end
            end
            -- Only update an already-loaded index whose roots contain it.
            if Roots.contains(M.active_roots, path) then snapshot[tostring(work.id)] = work end
        end
        revision = revision + 1
        if done then done(work) end
    end)
end
function M.load(roots, done, valid)
    local Background = require("ao3lib.ao3.background")
    if not Background.available() then return end
    local started = revision
    -- The worker receives its own process snapshot and serializes the result.
    local initial
    if snapshot and signature == Roots.signature(roots) then initial = copy(snapshot) end
    return Background.run(function()
        local Epub = require("ao3lib.library.epub")
        local lfs = require("libs/libkoreader-lfs")
        local found = initial or Epub.indexWorks(roots)
        local changed, missing = {}, {}
        for id, work in pairs(found) do
            local stat, err, code = lfs.attributes(work.path)
            if stat and stat.mode == "file" then
                local current = Epub.cached(work.path, stat, true)
                if current then
                    found[id] = current
                else
                    local entry = Epub.inspect(work.path)
                    if entry and entry.work then
                        changed[#changed + 1] = entry
                        local fresh = require("ao3lib.core.table").deepCopy(entry.work)
                        fresh.path = work.path
                        found[id] = nil
                        found[tostring(fresh.id)] = fresh
                    end
                end
            elseif not stat and (code == 2 or (type(err) == "string" and err:find("No such file", 1, true))) then
                if Roots.contains(roots, work.path, accessible) then
                    found[id] = nil
                    missing[#missing + 1] = { id = id, work = work }
                end
            end
        end
        return { found = found, changed = changed, missing = missing }
    end, function(result, err)
        if not result or (valid and not valid()) then
            done(nil, err)
            return
        end
        if revision ~= started then
            local current = M.get(roots)
            if current then
                done(current, nil)
            else
                M.load(roots, done, valid)
            end
            return
        end
        local Epub = require("ao3lib.library.epub")
        for _, entry in ipairs(result.changed) do
            Epub.accept(entry)
        end
        for _, item in ipairs(result.missing) do
            local path = item.work.path
            local lfs = require("libs/libkoreader-lfs")
            local stat, why, code = lfs.attributes(path)
            if
                Roots.contains(roots, path, accessible)
                and not stat
                and (code == 2 or (type(why) == "string" and why:find("No such file", 1, true)))
            then
                Epub.invalidate(path, true)
            else
                result.found[item.id] = item.work
            end
        end
        M.put(roots, result.found)
        done(result.found, nil)
    end, { valid = valid })
end
return M
