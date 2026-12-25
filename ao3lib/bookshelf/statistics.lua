-- Deferred aggregation and per-card controls for local AO3 statistics.
local _ = require("gettext")
local Pool = require("ao3lib.bookshelf.pool")
local logger = require("ao3lib.core.logger")
local M = {}

-- Share a single deferred tally across cards with the same scope and filters.
local cache = {}
local hits, misses = 0, 0
function M.metrics()
    local count, pending = 0, 0
    for __, entry in pairs(cache) do
        count = count + 1
        if entry.listeners then pending = pending + 1 end
    end
    return { count = count, pending = pending, hits = hits, misses = misses }
end

function M.tally(ctx, metric, aggregate, unread_chapters)
    local chip
    if M.get(ctx, "scope", "all") == "chip" then
        chip = require("lib/bookshelf_settings_store").read("active_chip", "recent")
    end
    local filter = M.get(ctx, "filter", {})
    local revision = Pool.revision()
    local progress = Pool.progressRevision(filter, unread_chapters)
    local key = metric .. "|" .. (chip or "") .. "|" .. require("lib/bookshelf_filter").signature(filter)
    local now = os.time()
    for id, item in pairs(cache) do
        if item.revision ~= revision or now - item.at >= 30 then cache[id] = nil end
    end
    local entry = cache[key]
    if entry and entry.progress == progress then
        hits = hits + 1
    else
        misses = misses + 1
        entry = { at = now, revision = revision, progress = progress, listeners = {} }
        cache[key] = entry
        require("ui/uimanager"):scheduleIn(0.05, function()
            local started = logger.isPerformance() and logger.nowMs()
            local report = started and require("ao3lib.library.history").profileLookups()
            local ready, count
            local ok, result = pcall(function()
                local books = Pool.books(chip, filter)
                if started then
                    ready, count = logger.nowMs(), #books
                end
                return aggregate(books)
            end)
            if not ok then logger.warn("AO3 statistics:", result) end
            if started and ready then
                logger.perf(
                    "statistics: card=%s works=%d pool_ms=%.2f aggregate_ms=%.2f",
                    metric:match("^[^:]+"),
                    count,
                    ready - started,
                    logger.nowMs() - ready
                )
                report("statistics")
            end
            entry.progress = Pool.progressRevision(filter, unread_chapters)
            entry.data = ok and result or { error = true }
            for refresh in pairs(entry.listeners) do
                refresh()
            end
            entry.listeners = nil
        end)
    end
    if entry.listeners and ctx.refresh then entry.listeners[ctx.refresh] = true end
    return entry.data
end

function M.get(ctx, key, default)
    if ctx.config then return ctx.config:get("ao3_" .. key, default) end
    return default
end

function M.settings(ctx, card, configure)
    if not ctx.config then return end
    local Kit = require("lib/bookshelf_module_kit")
    local Filter = require("lib/bookshelf_filter")
    local dialog
    local function option(key, value, label, default)
        return Kit.radioRow({
            label = label,
            active = M.get(ctx, key, default) == value,
            on_pick = function()
                ctx.config:set("ao3_" .. key, value)
                Kit.settingsReopen(ctx, dialog, card.show_settings)
            end,
        })
    end
    local function filters()
        return M.get(ctx, "filter", {})
    end
    local function edit()
        Pool.edit(ctx, dialog, filters, function(value)
            ctx.config:set("ao3_filter", value)
        end, card.show_settings)
    end
    local buttons = {}
    local function pairsOf(key, options, default)
        for i, item in ipairs(options) do
            if i % 2 == 1 then buttons[#buttons + 1] = {} end
            local row = buttons[#buttons]
            row[#row + 1] = option(key, item[1], item[2], default)
        end
    end
    local function open(fn)
        require("ui/uimanager"):close(dialog)
        fn()
    end
    configure(buttons, pairsOf, option, open)
    buttons[#buttons + 1] = { { text = _("Source"), enabled = false } }
    pairsOf("scope", { { "chip", _("Current shelf") }, { "all", _("All AO3 works") } }, "all")
    buttons[#buttons + 1] = { { text = _("Filters") .. " · " .. Filter.summary(filters()), callback = edit } }
    dialog = require("ui/widget/buttondialog"):new(Kit.withClose({
        title = card.title,
        title_align = "center",
        width_factor = 0.9,
        buttons = buttons,
    }))
    require("ui/uimanager"):show(dialog)
end

function M.cycle(ctx, styles, default)
    if not ctx.config then return end
    local chart = M.get(ctx, "chart", default)
    for i, style in ipairs(styles) do
        if style[1] == chart then
            ctx.config:set("ao3_chart", styles[i % #styles + 1][1])
            return
        end
    end
end

return M
