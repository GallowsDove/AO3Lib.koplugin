-- Only inspect live modules. Opening settings must not warm a cache or start work.
local T = require("ffi/util").template
local _ = require("gettext")
local M = {}

local function metrics(name)
    local module = package.loaded["ao3lib." .. name]
    if module and module.metrics then return module.metrics() end
end

local function reuse(data)
    local total = data.hits + data.misses
    if total == 0 then return _("No lookups yet") end
    return T(
        _("%1 hits, %2 misses (%3% hit rate)"),
        data.hits,
        data.misses,
        string.format("%.0f", 100 * data.hits / total)
    )
end

local function saveState(data)
    if data.saving then return _("Saving") end
    if data.dirty then return _("Save pending") end
    return _("No pending changes")
end

function M.report()
    local lines = {}
    local function add(format, ...)
        lines[#lines + 1] = T(format, ...)
    end
    local function section(title)
        lines[#lines + 1] = ""
        lines[#lines + 1] = title
    end
    local unused = _("Not loaded")
    add(_("KOReader Lua memory: %1 MiB"), string.format("%.1f", collectgarbage("count") / 1024))
    add(_("AO3 client: %1"), package.loaded["ao3lib.ao3.client"] and _("Loaded") or unused)
    local updates = package.loaded["ao3lib.updates.service"]
    if updates and updates.busy and updates.pending then
        add(_("Updates: %1, %2 queued"), updates.busy() and _("Running") or _("Idle"), #updates.pending())
    end

    local limit = require("ao3lib.ao3.rate_limit")
    local state = limit.metrics()
    section(_("AO3 rate limiting"))
    add(_("HTTP 429 responses: %1"), state.responses)
    add(_("Requests blocked locally: %1"), state.blocked)
    if state.last then add(_("Last rate limit: %1"), os.date("%x %X", state.last)) end
    if state.retry_at > os.time() then
        add(_("Remaining: %1 (until %2)"), limit.remaining(state), os.date("%X", state.retry_at))
    else
        add(_("No active cooldown"))
    end

    section(_("Bookshelf search"))
    local search = metrics("bookshelf.search")
    if search and search.searches > 0 then
        if search.enabled then
            add(_("Cached works: %1 / %2"), search.count, search.max_books)
            add(_("Search text: %1 / %2 KiB"), string.format("%.1f", search.bytes / 1024), search.max_bytes / 1024)
            if search.skipped > 0 then add(_("Skipped at capacity: %1"), search.skipped) end
        else
            add(_("Search cache unavailable"))
        end
        add(_("AO3 searches: %1"), search.searches)
        add("%1", reuse(search))
        if search.last_ms then add(_("Last AO3 pass: %1 ms"), string.format("%.1f", search.last_ms)) end
        add(
            _("Last pass: %1 reused, %2 built, %3 results added"),
            search.last_hits,
            search.last_misses,
            search.last_added
        )
        if (search.last_refreshed or 0) > 0 then add(_("Bookshelf fields refreshed: %1"), search.last_refreshed) end
    else
        add(_("No searches yet"))
    end

    section(_("EPUB metadata"))
    local epub = metrics("library.epub")
    if epub and epub.loaded then
        add(_("%1 AO3 works, %2 other EPUBs"), epub.works, epub.other)
        add("%1", reuse(epub))
        add(_("Failed scans: %1"), epub.failures)
        add("%1", saveState(epub))
    else
        add("%1", unused)
    end

    section(_("Local library"))
    local history = metrics("library.history")
    if history and history.failed then
        add(_("Download history unavailable. Saving disabled."))
    elseif history and history.loaded then
        add(_("Download history: %1 works"), history.count)
        add(_("History lookups: %1 progress, %2 full"), history.progress_reads, history.full_reads)
        if history.migrating then add(_("Binary migration pending")) end
        add("%1", saveState(history))
    else
        add(_("Download history: %1"), unused)
    end
    local library = metrics("library.local_cache")
    if library and library.loaded then
        add(_("Library snapshot: %1 works"), library.count)
    else
        add(_("Library snapshot: %1"), unused)
    end

    section(_("Bookshelf"))
    local sources = metrics("bookshelf.sources")
    if sources then
        add(_("Discovery: %1, %2 files"), sources.scanning and _("Scanning") or _("Idle"), sources.paths)
        add(_("Shelf queries: %1 cached, %2 queued"), sources.groups, sources.queued)
        if sources.building then add(_("Building shelf data…")) end
    end
    local stats = metrics("bookshelf.statistics")
    if stats then
        add(_("Widget tallies: %1 stored, %2 pending"), stats.count, stats.pending)
        add("%1", reuse(stats))
    else
        add(_("Widget tallies: %1"), unused)
    end

    section(_("About these measurements"))
    add(
        _(
            "Reopen to refresh. Rate-limit counts persist across sessions. Other counts cover this session in the main process."
        )
    )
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
