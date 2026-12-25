-- Per-card selection and order. The default grid needs only local EPUB fields.
local T = require("ffi/util").template
local _ = require("gettext")
local Stats = require("ao3lib.bookshelf.statistics")
local Format = require("ao3lib.core.format")
local M = {}

local defaults = { "works", "words", "chapters", "authors", "fandoms", "relationships" }
local metrics = {
    { "works", _("Works") },
    { "words", _("Words") },
    { "chapters", _("Chapters") },
    { "authors", _("Authors") },
    { "fandoms", _("Fandoms") },
    { "relationships", _("Relationships") },
    { "characters", _("Characters") },
    { "tags", _("Additional tags") },
    { "series", _("Series") },
    { "complete", _("Complete") },
    { "in_progress", _("Ongoing") },
    { "oneshots", _("One-shots") },
    { "unread", _("Unread works") },
    { "finished", _("Finished works") },
    { "unread_chapters", _("Unread chapters") },
    { "remaining", _("Time left") },
    { "pace", _("Est. WPM") },
    { "average", _("Words / work") },
    { "median", _("Median words") },
    { "per_chapter", _("Words / chapter") },
    { "longest", _("Longest (words)") },
    { "shortest", _("Shortest (words)") },
}
local labels = {}
for __, metric in ipairs(metrics) do
    labels[metric[1]] = metric[2]
end

local function selection(ctx)
    local items, seen = {}, {}
    for __, key in ipairs(Stats.get(ctx, "metrics", defaults)) do
        if labels[key] and not seen[key] then
            items[#items + 1] = key
            seen[key] = true
        end
    end
    if #items == 0 then return { unpack(defaults) } end
    return items, seen.unread_chapters
end

local function number(value)
    local digits = tostring(value or ""):gsub("[,%s]", "")
    if digits:match("^%d+$") then return tonumber(digits) end
end

local function add(t, key, value)
    if value then t[key] = (t[key] or 0) + value end
end

local unique = {
    authors = "ao3_authors",
    fandoms = "ao3_fandoms",
    relationships = "ao3_relationships",
    characters = "ao3_characters",
    tags = "ao3_tags",
    series = "series_ids",
}

-- Bookshelf's time-left sort uses KOReader's capped seconds per timed
-- page. Estimate a personal WPM from the same pages and AO3 word counts.
-- Include finished works outside the card's filters so unread-only cards
-- can still use the reader's history. Bound the number of statistics queries.
local function pace(repo)
    if not (repo._bookPace and repo._sidecarMd5) then return end
    local samples =
        require("ao3lib.bookshelf.pool").books(nil, { statuses = { reading = true, on_hold = true, finished = true } })
    local timedWords, seconds, attempts = 0, 0, 0
    for __, book in ipairs(samples) do
        local words = number((book._ao3_fields or {}).wordcount)
        if words and words > 0 then
            local md5 = repo._sidecarMd5(book.filepath)
            if md5 then
                local pages, timed, duration = repo._bookPace(md5)
                if pages and pages > 0 and timed and timed > 0 and duration and duration > 0 then
                    timedWords = timedWords + words * math.min(1, timed / pages)
                    seconds = seconds + duration
                end
            end
            attempts = attempts + 1
            if attempts >= 30 then break end
        end
    end
    if seconds >= 60 then return math.max(1, math.floor(60 * timedWords / seconds + 0.5)) end
end

local function readingTime(repo, books, totals)
    -- Filtering resolves progress on Bookshelf's light records without
    -- opening a sidecar for every untouched file.
    local pending = repo.applyFilter(books, { statuses = { unread = true, reading = true, on_hold = true } })
    if #pending == 0 then totals.remaining = 0 end
    for __, book in ipairs(pending) do
        local minutes = repo.timeLeftMinutes and repo.timeLeftMinutes(book.filepath)
        if type(minutes) == "number" then
            add(totals, "remaining", minutes)
        else
            local words = number((book._ao3_fields or {}).wordcount)
            if words then
                local pct = book._pct
                if not pct and book._status ~= "unread" then pct = repo.readProgress(book.filepath) end
                add(totals, "untimed", words * (1 - math.min(1, math.max(0, tonumber(pct) or 0))))
            end
        end
    end
end

local function summarize(books, keys)
    local want, sets, lengths = {}, {}, {}
    local totals = { works = #books, complete = 0, in_progress = 0, oneshots = 0 }
    for __, key in ipairs(keys) do
        want[key] = true
        if unique[key] then
            sets[key] = {}
            totals[key] = 0
        end
    end
    local repo = require("lib/bookshelf_book_repository")
    for __, status in ipairs({ "finished", "unread" }) do
        if want[status] then totals[status] = #repo.applyFilter(books, { statuses = { [status] = true } }) end
    end
    if want.remaining then readingTime(repo, books, totals) end
    if want.pace or (totals.untimed and totals.untimed > 0) then
        local ok, speed = pcall(pace, repo)
        if ok then totals.pace = speed end
    end
    local pairedWords, pairedChapters, known = 0, 0, 0
    for __, book in ipairs(books) do
        local f = book._ao3_fields or {}
        for key, seen in pairs(sets) do
            for _, value in ipairs(f[unique[key]] or {}) do
                local id = value:lower()
                if id ~= "" and not seen[id] then
                    seen[id] = true
                    totals[key] = totals[key] + 1
                end
            end
        end
        local words = number(f.wordcount)
        local chapters = tonumber((f.chapters or ""):match("^(%d+)/"))
        local status = (f.ao3_completion or {})[1]
        if status == "complete" or status == "in_progress" then add(totals, status, 1) end
        if chapters == 1 and status == "complete" then add(totals, "oneshots", 1) end
        add(totals, "chapters", chapters)
        if words then
            add(totals, "words", words)
            known = known + 1
            if want.median then lengths[#lengths + 1] = words end
            totals.longest = math.max(totals.longest or words, words)
            totals.shortest = math.min(totals.shortest or words, words)
            if chapters and chapters > 0 then
                pairedWords, pairedChapters = pairedWords + words, pairedChapters + chapters
            end
        end
        if want.unread_chapters and chapters then
            local progress = require("ao3lib.bookshelf.metadata").get(book.filepath, true, f)
            add(totals, "unread_chapters", progress.unread_chapters)
        end
    end
    if known > 0 then totals.average = totals.words / known end
    if pairedChapters > 0 then totals.per_chapter = pairedWords / pairedChapters end
    if #lengths > 0 then
        table.sort(lengths)
        local mid = math.ceil(#lengths / 2)
        totals.median = (lengths[mid] + lengths[math.floor(#lengths / 2) + 1]) / 2
    end
    return totals
end

local function display(key, value, compact)
    if not value then return "—" end
    if key == "remaining" then
        local minutes = math.ceil(value)
        if minutes < 60 then return T(_("%1 min"), minutes) end
        return T(_("%1h %2m"), math.floor(minutes / 60), string.format("%02d", minutes % 60))
    end
    value = math.floor(value + 0.5)
    if compact and value >= 1000 then
        local unit = value >= 999950000 and 3 or value >= 999950 and 2 or 1
        return (string.format("%.1f", value / 1000 ^ unit):gsub("%.0$", "")) .. ({ "K", "M", "B" })[unit]
    end
    return Format.integer(value)
end

function M.render(ctx)
    local Charts = require("ao3lib.bookshelf.charts")
    local keys, unread_chapters = selection(ctx)
    local sorted = { unpack(keys) }
    table.sort(sorted)
    local data = Stats.tally(ctx, "overview:" .. table.concat(sorted, ","), function(books)
        return summarize(books, keys)
    end, unread_chapters)
    if not data then return Charts.message(ctx, _("Counting works…")) end
    if data.error then return Charts.message(ctx, _("AO3 library unavailable")) end
    if data.works == 0 then return Charts.message(ctx, _("No matching AO3 works")) end
    local compact = Stats.get(ctx, "compact", true)
    local speed = data.pace or Stats.get(ctx, "wpm", 250)
    local cells = {}
    for i, key in ipairs(keys) do
        local value = data[key]
        if key == "remaining" and data.untimed then value = (value or 0) + data.untimed / speed end
        cells[i] = { label = labels[key], value = display(key, value, compact) }
    end
    return Charts.overview(ctx, cells, Stats.get(ctx, "columns", 0), Stats.get(ctx, "labels", true))
end

local function choose(ctx)
    local menu
    local keys = selection(ctx)
    local function rows()
        local order, items = {}, {}
        for i, key in ipairs(keys) do
            order[key] = i
        end
        for i, metric in ipairs(metrics) do
            local pos = order[metric[1]]
            items[i] = { key = metric[1], pos = pos, text = (pos and pos .. ". " or "") .. metric[2] }
        end
        return items
    end
    menu = require("ui/widget/menu"):new(require("ao3lib.ui.widgets").menu({
        title = _("Select overview metrics"),
        item_table = rows(),
        onMenuSelect = function(self, item)
            if item.pos and #keys == 1 then
                require("ui/uimanager"):show(
                    require("ui/widget/notification"):new({ text = _("Keep at least one metric") })
                )
                return true
            end
            if item.pos then
                table.remove(keys, item.pos)
            else
                keys[#keys + 1] = item.key
            end
            ctx.config:set("ao3_metrics", { unpack(keys) })
            self.item_table = rows()
            self:updateItems()
            return true
        end,
    }))
    require("ui/uimanager"):show(menu)
end

local function reorder(ctx)
    local items, widget = {}
    for i, key in ipairs(selection(ctx)) do
        items[i] = { key = key, text = labels[key] }
    end
    widget = require("ui/widget/sortwidget"):new({
        title = _("Arrange overview metrics"),
        item_table = items,
        callback = function()
            local keys = {}
            for i, item in ipairs(widget.item_table) do
                keys[i] = item.key
            end
            ctx.config:set("ao3_metrics", keys)
        end,
    })
    require("ui/uimanager"):show(widget)
end

function M.show_settings(ctx)
    Stats.settings(ctx, require("ao3lib.bookshelf.modules").overview, function(buttons, pairsOf, option, open)
        buttons[1] = {
            {
                text = _("Select metrics"),
                callback = function()
                    open(function()
                        choose(ctx)
                    end)
                end,
            },
            {
                text = _("Reorder"),
                callback = function()
                    open(function()
                        reorder(ctx)
                    end)
                end,
            },
        }
        buttons[2] = { { text = _("Columns"), enabled = false } }
        buttons[3] = { option("columns", 0, _("Auto"), 0) }
        for i = 1, 4 do
            buttons[3][i + 1] = option("columns", i, tostring(i), 0)
        end
        pairsOf("compact", { { true, _("Compact") }, { false, _("Full numbers") } }, true)
        pairsOf("labels", { { true, _("Show labels") }, { false, _("Hide labels") } }, true)
        for __, key in ipairs(selection(ctx)) do
            if key == "remaining" then
                buttons[#buttons + 1] = { { text = _("Fallback speed (words per minute)"), enabled = false } }
                local row = {}
                for i, speed in ipairs({ 150, 200, 250, 300, 350 }) do
                    row[i] = option("wpm", speed, tostring(speed), 250)
                end
                buttons[#buttons + 1] = row
            end
        end
    end)
end

function M.on_tap(ctx)
    if ctx.config then ctx.config:set("ao3_compact", not Stats.get(ctx, "compact", true)) end
end

return M
