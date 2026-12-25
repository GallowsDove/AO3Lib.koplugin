-- Each work contributes exactly one of its displayed badges per dimension.
local _ = require("gettext")
local Badges = require("ao3lib.bookshelf.badges")
local Stats = require("ao3lib.bookshelf.statistics")
local M = {}

local dimensions = {
    { _("Rating"), "rating-general-audience", "rating-teen", "rating-mature", "rating-explicit", "rating-notrated" },
    {
        _("Category"),
        "category-gen",
        "category-het",
        "category-slash",
        "category-femslash",
        "category-multi",
        "category-other",
        "category-none",
    },
    { _("Warnings"), "warning-no", "warning-choosenotto", "warning-yes", "warning-external-work", "unknown" },
    { _("Completion"), "complete-yes", "complete-no", "unknown" },
}
local styles = {
    { "ring", _("Doughnut") },
    { "grid", _("Waffle") },
    { "columns", _("Columns") },
    { "bar", _("Segmented bar") },
    { "rows", _("Horizontal bars") },
}

local function defaultChart()
    local screen = require("device").screen
    return screen.isColorEnabled and screen:isColorEnabled() and "ring" or "rows"
end

local function counts(books)
    local result = { total = #books }
    for __, book in ipairs(books) do
        local symbols = Badges.symbols(book._ao3_fields or {})
        for i = 1, 4 do
            local key = symbols[i] or "unknown"
            local group = result[i] or {}
            result[i] = group
            group[key] = (group[key] or 0) + 1
        end
    end
    return result
end

function M.render(ctx)
    local charts = require("ao3lib.bookshelf.charts")
    local index = Stats.get(ctx, "dimension", 1)
    local dim = dimensions[index]
    local data = Stats.tally(ctx, "distribution", counts)
    if not data then return charts.message(ctx, _("Counting works…")) end
    if data.error then return charts.message(ctx, _("AO3 library unavailable")) end
    if data.total == 0 then return charts.message(ctx, _("No matching AO3 works")) end
    local items = {}
    for i = 2, #dim do
        local n = data[index][dim[i]]
        if n then items[#items + 1] = { icon = dim[i], count = n } end
    end
    return charts.draw(
        ctx,
        items,
        data.total,
        Stats.get(ctx, "chart", defaultChart()),
        Stats.get(ctx, "values", "percent")
    )
end

function M.show_settings(ctx)
    Stats.settings(ctx, require("ao3lib.bookshelf.modules").distribution, function(buttons, pairsOf)
        local choices = {}
        for i, dim in ipairs(dimensions) do
            choices[i] = { i, dim[1] }
        end
        pairsOf("dimension", choices, 1)
        buttons[#buttons + 1] = { { text = _("Chart"), enabled = false } }
        pairsOf("chart", styles, defaultChart())
        pairsOf("values", { { "percent", _("Percentages") }, { "count", _("Counts") } }, "percent")
    end)
end

function M.on_tap(ctx)
    Stats.cycle(ctx, styles, defaultChart())
end

return M
