-- Only inspect live modules. Opening settings must not warm a cache or start work.
local _ = require("gettext")
local M = {}

local function metrics(name)
    local module = package.loaded["ao3lib." .. name]
    if module and module.metrics then return module.metrics() end
end

local function reuse(data)
    local total = data.hits + data.misses
    if total == 0 then return _("No lookups yet") end
    return string.format(_("%d hits, %d misses (%.0f%% hit rate)"), data.hits, data.misses, 100 * data.hits / total)
end

local function saveState(data)
    if data.saving then return _("Saving") end
    if data.dirty then return _("Save pending") end
    return _("No pending changes")
end

function M.report()
    local lines = {}
    local function add(format, ...)
        lines[#lines + 1] = string.format(format, ...)
    end
    local function section(title)
        lines[#lines + 1] = ""
        lines[#lines + 1] = title
    end
    local unused = _("Not loaded")
    add(_("KOReader Lua memory: %.1f MiB"), collectgarbage("count") / 1024)
    add(_("AO3 client: %s"), package.loaded["ao3lib.ao3.client"] and _("Loaded") or unused)
    local updates = package.loaded["ao3lib.updates.service"]
    if updates and updates.busy and updates.pending then
        add(_("Updates: %s, %d queued"), updates.busy() and _("Running") or _("Idle"), #updates.pending())
    end

    section(_("Bookshelf search"))
    local search = metrics("bookshelf.search")
    if search and search.searches > 0 then
        if search.enabled then
            add(_("Cached works: %d / %d"), search.count, search.max_books)
            add(_("Search text: %.1f / %d KiB"), search.bytes / 1024, search.max_bytes / 1024)
            if search.skipped > 0 then add(_("Skipped at capacity: %d"), search.skipped) end
        else
            add(_("Search cache unavailable"))
        end
        add(_("AO3 searches: %d"), search.searches)
        add("%s", reuse(search))
        if search.last_ms then add(_("Last AO3 pass: %.1f ms"), search.last_ms) end
        add(
            _("Last pass: %d reused, %d built, %d results added"),
            search.last_hits,
            search.last_misses,
            search.last_added
        )
        if (search.last_refreshed or 0) > 0 then add(_("Bookshelf fields refreshed: %d"), search.last_refreshed) end
    else
        add(_("No searches yet"))
    end

    section(_("EPUB metadata"))
    local epub = metrics("library.epub")
    if epub and epub.loaded then
        add(_("%d AO3 works, %d other EPUBs"), epub.works, epub.other)
        add("%s", reuse(epub))
        add(_("Failed scans: %d"), epub.failures)
        add("%s", saveState(epub))
    else
        add("%s", unused)
    end

    section(_("Local library"))
    local history = metrics("library.history")
    if history and history.failed then
        add(_("Download history unavailable. Saving disabled."))
    elseif history and history.loaded then
        add(_("Download history: %d works"), history.count)
        add(_("History lookups: %d progress, %d full"), history.progress_reads, history.full_reads)
        if history.migrating then add(_("Binary migration pending")) end
        add("%s", saveState(history))
    else
        add(_("Download history: %s"), unused)
    end
    local library = metrics("library.local_cache")
    if library and library.loaded then
        add(_("Library snapshot: %d works"), library.count)
    else
        add(_("Library snapshot: %s"), unused)
    end

    section(_("Bookshelf"))
    local sources = metrics("bookshelf.sources")
    if sources then
        add(_("Discovery: %s, %d files"), sources.scanning and _("Scanning") or _("Idle"), sources.paths)
        add(_("Shelf queries: %d cached, %d queued"), sources.groups, sources.queued)
        if sources.building then add(_("Building shelf data…")) end
    end
    local stats = metrics("bookshelf.statistics")
    if stats then
        add(_("Widget tallies: %d stored, %d pending"), stats.count, stats.pending)
        add("%s", reuse(stats))
    else
        add(_("Widget tallies: %s"), unused)
    end

    section(_("About these measurements"))
    add(_("Reopen to refresh. Counts cover this KOReader session in the main process."))
    add(_("Search timing excludes native Bookshelf search. Text size excludes Lua overhead."))
    return table.concat(lines, "\n")
end

function M.show()
    require("ui/uimanager"):show(require("ui/widget/textviewer"):new({
        title = _("Performance"),
        text = M.report(),
    }))
end

return M
