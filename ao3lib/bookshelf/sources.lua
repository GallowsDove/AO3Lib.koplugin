-- Local AO3 shelves. Discovery is incremental and read-only; Bookshelf keeps
-- ownership of filtering, sorting, cover loading and opening local files.
local logger = require("ao3lib.core.logger")
local _ = require("gettext")
local Roots = require("ao3lib.library.roots")
local Epub = require("ao3lib.library.epub")
local Metadata = require("ao3lib.bookshelf.metadata")
local deepEqual = require("ao3lib.core.table").deepEqual
local M = {}
local ids = { "ao3_downloaded", "ao3_authors", "ao3_fandoms" }
local groups =
    { ao3_authors = { key = "ao3_authors", kind = "author" }, ao3_fandoms = { key = "ao3_fandoms", kind = "genre" } }
local state = { paths = {}, generation = 0, dirty = true }
local Sources, Repo, cache
local revision, progress_revision = 0, 0
local published_epochs = 0
local warmCache
local copy = require("ao3lib.core.table").shallowCopy
function M.metrics()
    local groups = 0
    if cache then
        for __, query in pairs(cache.queries) do
            if query.list then groups = groups + 1 end
        end
    end
    return {
        paths = #state.paths,
        scanning = state.busy,
        groups = groups,
        queued = cache and #cache.queue or 0,
        building = cache and cache.job ~= nil,
    }
end

local function trace(...)
    local ok, logger = pcall(require, "ao3lib.core.logger")
    if ok and logger.info then logger.info("AO3 shelf:", ...) end
end
local function notify()
    if not Sources.revision and Repo and Repo.cacheEpoch and Repo.invalidateBookCache then
        -- Older Bookshelf versions only expire tile counts and covers on
        -- repository changes. Newer ones track Sources.changed per source.
        local before = Repo.cacheEpoch()
        Repo.invalidateBookCache("ao3-source")
        -- Our publication is an output, not an input change. Exclude only
        -- its own epoch increment so queued AO3 workers keep their results;
        -- later native invalidations still change the stamp below.
        published_epochs = published_epochs + (Repo.cacheEpoch() - before)
    end
    if Sources then
        for __, id in ipairs(ids) do
            Sources.changed(id)
        end
    end
end
local function publish(works)
    state.paths = {}
    for __, work in pairs(works) do
        if type(work.path) == "string" then state.paths[#state.paths + 1] = work.path end
    end
    if not cache then table.sort(state.paths) end
end
local function finishWaiters()
    local waiters = state.waiters or {}
    state.waiters = nil
    for __, fn in ipairs(waiters) do
        pcall(fn)
    end
end
local function ensureScan(force, done)
    local paths = Roots.configured()
    local signature = Roots.signature(paths)
    if signature ~= state.signature then
        state.generation = state.generation + 1
        state.signature, state.paths, state.busy, state.dirty, state.works = signature, {}, false, true, nil
        if cache then cache:clear() end
    end
    if done then
        state.waiters = state.waiters or {}
        state.waiters[#state.waiters + 1] = done
    end
    if state.busy then return end
    -- Check expiry on shelf access only. Idle devices need no timer.
    if not force and not state.dirty then
        if require("ao3lib.core.config"):readSetting("periodic_library_scan", false) ~= true then return end
        local minutes = require("ao3lib.bookshelf.scan_interval").minutes()
        if os.time() - state.completed < minutes * 60 then return end
    end
    state.busy, state.dirty = true, false
    local initial = state.works == nil
    local epub_revision = initial and Epub.revision and Epub.revision()
    trace("discovery started", "forced", tostring(not not force))
    local generation = state.generation
    local function finish(works, err)
        if generation ~= state.generation then return end
        state.busy = false
        -- A file changed after the walk started. Keep the refresh callbacks
        -- until a scan covering the change has completed.
        if state.dirty then return ensureScan(force) end
        publish(works)
        local changed = force or not deepEqual(state.works, works)
        -- The first scan has no previous discovery snapshot. Compare it to
        -- the warm catalog instead, unless EPUB metadata changed mid-scan.
        if
            initial
            and cache
            and not force
            and not err
            and epub_revision
            and epub_revision == Epub.revision()
            and cache:matchesPaths(state.paths)
        then
            changed = false
        end
        local count = 0
        for _ in pairs(works or {}) do
            count = count + 1
        end
        trace(
            "discovery finished",
            "works",
            count,
            "changed",
            tostring(not not changed),
            "error",
            tostring(err or "none")
        )
        state.works = works
        state.completed = os.time()
        if changed then revision = revision + 1 end
        if err then
            state.dirty = true
            require("ao3lib.core.logger").warn("AO3 shelf discovery:", err)
        end
        finishWaiters()
        -- An invalidation may have arrived during the scan. Even an unchanged
        -- scan must restart any warmup that was deferred while it was busy.
        if warmCache then warmCache() end
        if changed then notify() end
    end
    local ok, err = pcall(function()
        require("ao3lib.library.discovery").scan(paths, finish, function()
            return generation ~= state.generation
        end, {
            read_only = true,
            borrow_metadata = true,
            progress = function(works)
                if generation == state.generation and not cache then
                    publish(works)
                    notify()
                end
            end,
        })
    end)
    if not ok then
        state.busy, state.dirty = false, true
        finishWaiters()
        require("ao3lib.core.logger").warn("AO3 shelf discovery:", err)
    end
end

-- Coalesce file events (including folder deletes) into one discovery pass.
local scan_scheduled = false
function M.libraryChanged()
    if not Sources then return end
    state.dirty = true
    if state.busy or scan_scheduled then return end
    scan_scheduled = true
    require("ui/uimanager"):scheduleIn(1, function()
        scan_scheduled = false
        ensureScan()
    end)
end

-- Library maintenance already walked both roots. Reuse its successful result.
function M.acceptScan(paths, works)
    if not Sources then return end
    local signature = Roots.signature(paths)
    if signature ~= Roots.signature(Roots.configured()) then return end
    if state.busy or signature ~= state.signature then
        state.generation = state.generation + 1
        if signature ~= state.signature and cache then cache:clear() end
    end
    state.signature, state.works, state.busy, state.dirty = signature, works, false, false
    state.completed = os.time()
    publish(works)
    revision = revision + 1
    finishWaiters()
    if warmCache then warmCache() end
    notify()
end

-- Native metadata can change while the EPUB stays put. Keep the EPUB
-- fallbacks so a field removed from Bookshelf does not retain its old value.
local function nativeRecord(path, defaults)
    local record = {}
    if Repo.lightMetaFor then
        local ok, meta = pcall(Repo.lightMetaFor, path)
        if ok and meta then record = copy(meta) end
    end
    record.filepath = path
    record.title = record.title or defaults.title
    record.authors = record.authors or defaults.authors
    record.author = record.author or record.authors[1]
    record.description = record.description or defaults.description
    record.lang = record.lang or defaults.lang
    record.filename = record.filename or path:match("([^/]+)$")
    record.format = record.format or "EPUB"
    return record
end

local function byTitle(a, b)
    if (a.title or ""):lower() ~= (b.title or ""):lower() then
        return (a.title or ""):lower() < (b.title or ""):lower()
    end
    return a.filepath < b.filepath
end

local function buildRecords(bootstrap_paths)
    local started = logger.isPerformance() and logger.nowMs()
    local report = started and Epub.profile and Epub.profile("catalog")
    local epub_ms, native_ms, fields_ms = 0, 0, 0
    local out, seen, paths = {}, {}, {}
    for i, path in ipairs(bootstrap_paths or state.paths) do
        paths[i] = path
    end
    table.sort(paths)
    local sorted = started and logger.nowMs()
    -- Only forked builds serialize their records before handing them to
    -- Bookshelf. In-process builds must own mutable lists.
    local borrow = cache and cache.worker
    local read = bootstrap_paths and Epub.cached or Epub.read
    for __, path in ipairs(paths) do
        local mark = started and logger.nowMs()
        local ok, work = pcall(read, path, nil, borrow)
        if started then epub_ms = epub_ms + logger.nowMs() - mark end
        if ok and work and not seen[tostring(work.id)] then
            seen[tostring(work.id)] = true
            local defaults = {
                title = work.title,
                authors = work.authors or { work.author or _("Anonymous") },
                description = work.summary,
                lang = work.language,
            }
            if started then mark = logger.nowMs() end
            local record = nativeRecord(path, defaults)
            if started then
                local now = logger.nowMs()
                native_ms, mark = native_ms + now - mark, now
            end
            if borrow and Epub.cachedFingerprint then
                defaults.size, defaults.mtime, defaults.change = Epub.cachedFingerprint(path)
            end
            record._ao3_defaults = defaults
            record._ao3_fields = Metadata.fromWork(work)
            if started then fields_ms = fields_ms + logger.nowMs() - mark end
            out[#out + 1] = record
        end
    end
    local built = started and logger.nowMs()
    table.sort(out, byTitle)
    if started then
        logger.perf(
            "catalog: bootstrap=%s paths=%d records=%d paths_ms=%.2f epub_ms=%.2f native_ms=%.2f fields_ms=%.2f sort_ms=%.2f",
            tostring(bootstrap_paths ~= nil),
            #paths,
            #out,
            sorted - started,
            epub_ms,
            native_ms,
            fields_ms,
            logger.nowMs() - built
        )
        if report then report() end
    end
    return out
end

-- Run in the worker. Send only changed Bookshelf fields back to the UI.
local function refreshRecords(catalog, paths)
    local started = logger.isPerformance() and logger.nowMs()
    local checked, changed = 0, 0
    local changes = {}
    for i, old in ipairs(catalog) do
        if not paths or paths[old.filepath] then
            local record = nativeRecord(old.filepath, old._ao3_defaults)
            local native = copy(old)
            native._ao3_defaults, native._ao3_fields = nil, nil
            checked = checked + 1
            if not deepEqual(native, record) then
                changes[i] = record
                changed = changed + 1
            end
        end
    end
    if started then
        logger.perf(
            "catalog refresh: checked=%d changed=%d elapsed_ms=%.2f",
            checked,
            changed,
            logger.nowMs() - started
        )
    end
    return changes
end

local function records()
    if cache and cache.worker then return cache:records() end
    ensureScan()
    if cache then return cache:records() end
    return buildRecords()
end

local function grouped(books, spec)
    local by_name, out = {}, {}
    for __, book in ipairs(books) do
        local ok, data = true, book._ao3_fields
        if not data then
            ok, data = pcall(Metadata.get, book.filepath, false)
        end
        local values = ok and data and data[spec.key] or {}
        local unknown = #values == 0 and spec.key == "ao3_fandoms"
        if unknown then values = { _("Unknown fandom") } end
        for __, name in ipairs(values) do
            local group = by_name[name]
            if not group then
                group = {
                    kind = spec.kind,
                    title = name,
                    series_name = name,
                    books = {},
                    filepaths = {},
                    book_count = 0,
                    latest = 0,
                    _fanfic_ao3 = { key = spec.key, value = name, source = "ao3_downloaded", unknown = unknown or nil },
                }
                by_name[name] = group
                out[#out + 1] = group
            end
            group.books[#group.books + 1] = book
            group.filepaths[#group.filepaths + 1] = book.filepath
            group.book_count = #group.books
            group.latest = math.max(group.latest, tonumber(book.last_opened) or 0)
        end
    end
    return out
end

-- Closing a book or editing several books can drop multiple caches. Wait
-- for the burst to settle before asking the worker for the latest snapshot.
local function watchInvalidations()
    local scheduled = false
    local function scheduleWarm()
        if scheduled then return end
        scheduled = true
        require("ui/uimanager"):scheduleIn(1, function()
            scheduled = false
            warmCache()
        end)
    end
    if type(Repo.onCacheInvalidation) == "function" then
        Repo.onCacheInvalidation(M, function(_, event)
            if event.kind == "invalidateBookCache" and event.reason == "ao3-source" then return end
            scheduleWarm()
        end)
        return
    end

    -- Older Bookshelf versions only notify data generation changes. Wrap
    -- their invalidators too so cache-only changes (e.g. favourites) reach us.
    if type(Repo.onDataGeneration) == "function" then Repo.onDataGeneration(M, scheduleWarm) end
    for name, fn in pairs(Repo) do
        if type(fn) == "function" and (name:match("^invalidate") or name == "forgetBook") then
            local original_invalidate, method = fn, name
            Repo[name] = function(...)
                local own = method == "invalidateBookCache" and select(1, ...) == "ao3-source"
                local function done(...)
                    if not own then scheduleWarm() end
                    return ...
                end
                return done(original_invalidate(...))
            end
        end
    end
end

function M.install(repository)
    local ok, registry = pcall(require, "lib/bookshelf_sources")
    if
        not ok
        or registry.API ~= 1
        or type(registry.register) ~= "function"
        or type(repository.getBySource) ~= "function"
    then
        return false
    end
    Sources, Repo = registry, repository
    local labels =
        { ao3_downloaded = _("AO3 downloaded works"), ao3_authors = _("AO3 authors"), ao3_fandoms = _("AO3 fandoms") }
    for __, id in ipairs(ids) do
        local registered = Sources.register(id, {
            api = 1,
            label = function()
                return labels[id]
            end,
            available = function()
                return true
            end,
            list = records,
            library = id == "ao3_downloaded",
            sort_default = { { key = groups[id] and "series_name" or "title", reverse = false } },
            -- Bookshelf also invalidates sources for progress and status edits.
            invalidate = function(path)
                progress_revision = progress_revision + 1
                if cache then cache:progressChanged(path) end
            end,
            refresh = function(_, _, done)
                ensureScan(true, done)
            end,
        })
        if not registered then return false end
    end
    if Repo._fanfic_sources_installed then return true end
    local original = Repo.getBySource
    local function calculate(source, filter, priority)
        local books = original(source, filter, nil, 0, nil, { light_only = true }) or {}
        local list = grouped(books, groups[source.kind])
        table.sort(
            list,
            require("lib/bookshelf_sort_engine").chainedComparator(
                priority or { { key = "series_name", reverse = false } }
            )
        )
        return list
    end
    local background_ok, background = pcall(require, "ao3lib.ao3.background")
    local default_priority = { { key = "series_name", reverse = false } }
    if background_ok and background.available() then
        cache = require("ao3lib.bookshelf.source_cache").new({
            catalogStamp = function()
                return state.generation .. ":" .. revision
            end,
            dataGeneration = function()
                return Repo.dataGeneration and Repo.dataGeneration() or 0
            end,
            stamp = function()
                return table.concat({
                    state.generation,
                    revision,
                    progress_revision,
                    Repo.dataGeneration and Repo.dataGeneration() or 0,
                    Repo.cacheEpoch and Repo.cacheEpoch() - published_epochs or 0,
                }, ":")
            end,
            busy = function()
                return state.busy
            end,
            bootstrap = function()
                if type(Epub.candidatePaths) ~= "function" then return {} end
                local paths = Roots.configured()
                return Epub.candidatePaths(paths)
            end,
            summaries = Epub.cachedSummaries,
            build = buildRecords,
            refresh = refreshRecords,
            byTitle = byTitle,
            specs = groups,
            filtered = function(query)
                return original(query.source, query.filter, nil, 0, nil, { light_only = true }) or {}
            end,
            default_queries = function()
                local queries = {
                    { kind = "ao3_authors", source = { kind = "ao3_authors" }, priority = default_priority },
                    { kind = "ao3_fandoms", source = { kind = "ao3_fandoms" }, priority = default_priority },
                }
                local ok, settings = pcall(require, "lib/bookshelf_settings_store")
                local read, tabs = false, nil
                if ok and type(settings.read) == "function" then
                    read, tabs = pcall(settings.read, "tabs", {})
                end
                if read and type(tabs) == "table" then
                    for _, tab in ipairs(tabs) do
                        local source = type(tab) == "table" and tab.source
                        if type(source) == "table" and groups[source.kind] then
                            local filter = tab.filter
                            if type(filter) == "table" and next(filter) == nil then filter = nil end
                            queries[#queries + 1] = {
                                kind = source.kind,
                                source = source,
                                filter = filter,
                                priority = tab.sort_priority or default_priority,
                            }
                        end
                    end
                end
                trace("startup queries", #queries, "saved settings available", tostring(read))
                return queries
            end,
            changed = notify,
        })
        warmCache = function()
            -- The worker prepares the saved grouped shelves as well as the
            -- defaults, using the same EPUB catalog for all of them.
            if state.busy then
                -- Bookshelf's initial metadata sweep invalidates generation zero.
                -- Its listener will warm the shelf, or discovery will finish first.
                if
                    not state.works
                    and (Repo.onCacheInvalidation or Repo.onDataGeneration)
                    and Repo.dataGeneration
                    and Repo.dataGeneration() == 0
                then
                    return
                end
                cache:bootstrap({ kind = "ao3_authors" }, default_priority)
            else
                cache:groups({ kind = "ao3_authors" }, nil, default_priority, 0, 1)
            end
        end
        watchInvalidations()
    end
    Repo.getBySource = function(source, filter, priority, offset, limit, opts)
        local spec = groups[type(source) == "table" and source.kind]
        if not spec then return original(source, filter, priority, offset, limit, opts) end
        if cache then
            ensureScan()
            if type(filter) == "table" and next(filter) == nil then filter = nil end
            priority = priority or default_priority
            return cache:groups(source, filter, priority, offset, limit)
        end
        local list = calculate(source, filter, priority)
        local page, total = {}, #list
        for i = (offset or 0) + 1, math.min((offset or 0) + (limit or total), total) do
            page[#page + 1] = list[i]
        end
        return page, total
    end
    Repo._fanfic_sources_installed = true
    if cache then
        ensureScan(false)
        if state.busy then warmCache() end
    end
    return true
end

-- Native Bookshelf records have no attached fields. Consult only the
-- published catalog; a lookup must never schedule discovery or a rebuild.
function M.catalogFields(path)
    if not cache or cache.worker then return end
    local book = cache:recordForPath(path)
    if book and book._ao3_defaults.size and Epub.isCurrent(path, book._ao3_defaults) then return book._ao3_fields end
end

-- nil preserves the legacy synchronous path on runtimes without workers.
function M.members(key, value, unknown)
    if cache and groups[key] then
        ensureScan()
        return cache:members(key, value, unknown)
    end
end

return M
