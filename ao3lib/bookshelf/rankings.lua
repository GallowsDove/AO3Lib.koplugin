-- Rank local works by their AO3 fields. A crossover contributes once to
-- each fandom, even if the EPUB repeats a tag or uses a case variant.
local _ = require("gettext")
local Stats = require("ao3lib.bookshelf.statistics")
local M = {}

local groups = {
    { "ao3_fandoms", _("Fandoms") },
    { "ao3_relationships", _("Relationships") },
    { "ao3_characters", _("Characters") },
    { "ao3_authors", _("Authors") },
    { "ao3_tags", _("Additional tags") },
    { "language", _("Languages") },
}
local metrics = {
    { "works", _("Works") },
    { "words", _("Words") },
    { "finished", _("Finished works") },
    { "unread", _("Unread works") },
}
local styles = { { "bars", _("Bars") }, { "table", _("Table") }, { "podium", _("Podium") } }

local function number(value)
    local digits = tostring(value or ""):gsub("[,%s]", "")
    if digits:match("^%d+$") then return tonumber(digits) end
end

local function rank(books, group, metric)
    if metric == "finished" or metric == "unread" then
        books = require("lib/bookshelf_book_repository").applyFilter(books, { statuses = { [metric] = true } })
    end
    local totals, ranked = {}, {}
    for __, book in ipairs(books) do
        local fields = book._ao3_fields or {}
        local names = group == "language" and { book.lang } or fields[group]
        local value = 1
        if metric == "words" then value = number(fields.wordcount) end
        if value and names then
            local seen = {}
            for __, name in ipairs(names) do
                local key = name:lower()
                if key ~= "" and not seen[key] then
                    seen[key] = true
                    local row = totals[key]
                    if not row then
                        row = { name = name, key = key, value = 0 }
                        totals[key] = row
                        ranked[#ranked + 1] = row
                    end
                    row.value = row.value + value
                end
            end
        end
    end
    table.sort(ranked, function(a, b)
        if a.value == b.value then return a.key < b.key end
        return a.value > b.value
    end)
    -- Avoid retaining a whole tag dictionary for each cached card.
    for i = #ranked, 11, -1 do
        ranked[i] = nil
    end
    return ranked
end

local function selectedMetric(ctx)
    local metric = Stats.get(ctx, "metric", "works")
    for __, item in ipairs(metrics) do
        if metric == item[1] then return metric end
    end
    return "works"
end

function M.render(ctx)
    local Charts = require("ao3lib.bookshelf.charts")
    local group = Stats.get(ctx, "group", "ao3_fandoms")
    local metric = selectedMetric(ctx)
    local key = "rankings:" .. group .. ":" .. metric
    local data = Stats.tally(ctx, key, function(books)
        return rank(books, group, metric)
    end)
    if not data then return Charts.message(ctx, _("Ranking works…")) end
    if data.error then return Charts.message(ctx, _("AO3 library unavailable")) end
    if #data == 0 then return Charts.message(ctx, _("No matching ranking data")) end
    return Charts.rankings(ctx, data, Stats.get(ctx, "chart", "bars"), Stats.get(ctx, "limit", 5))
end

function M.show_settings(ctx)
    if ctx.config and Stats.get(ctx, "metric", "works") ~= selectedMetric(ctx) then
        ctx.config:set("ao3_metric", "works")
    end
    Stats.settings(ctx, require("ao3lib.bookshelf.modules").rankings, function(buttons, pairsOf, option)
        pairsOf("group", groups, "ao3_fandoms")
        buttons[#buttons + 1] = { { text = _("Rank by"), enabled = false } }
        pairsOf("metric", metrics, "works")
        local row = {}
        for i, style in ipairs(styles) do
            row[i] = option("chart", style[1], style[2], "bars")
        end
        buttons[#buttons + 1] = row
        buttons[#buttons + 1] = {
            option("limit", 3, _("Top 3"), 5),
            option("limit", 5, _("Top 5"), 5),
            option("limit", 10, _("Top 10"), 5),
        }
    end)
end

function M.on_tap(ctx)
    Stats.cycle(ctx, styles, "bars")
end

return M
