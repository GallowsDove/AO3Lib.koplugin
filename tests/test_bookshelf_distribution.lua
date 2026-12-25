-- Headless chart paint, geometry, settings and tally tests.
dofile("tests/support/i18n.lua")
package.path = "./?.lua;" .. package.path
local function stub(name, value)
    package.loaded[name] = value
end
local function identity(v)
    return v
end
stub("logger", {})
stub("gettext", identity)
stub("ao3lib.core.config", {
    readSetting = function(_, key, default)
        return default
    end,
})
local jobs, reads, epoch, books, shown = {}, 0, 0, {}
stub("ui/uimanager", {
    scheduleIn = function(_, delay, fn)
        jobs[#jobs + 1] = fn
    end,
    show = function(_, dialog)
        shown = dialog
    end,
})
stub("lib/bookshelf_sources", {
    list = function(id)
        assert(id == "ao3_downloaded")
        reads = reads + 1
        return books
    end,
})
stub("lib/bookshelf_filter", {
    signature = function(f)
        return f.test or ""
    end,
    summary = function()
        return "None"
    end,
})
stub("lib/bookshelf_book_repository", {
    cacheEpoch = function()
        return epoch
    end,
    applyFilter = function(rows, f)
        return f.test and { rows[1] } or rows
    end,
})
local Widget = {}
function Widget:extend()
    return setmetatable({}, { __index = self })
end
function Widget:new(t)
    return setmetatable(t, { __index = self })
end
function Widget:getSize()
    return self.dimen
end
stub("ui/widget/widget", Widget)
stub("ui/widget/buttondialog", Widget)
stub("ui/geometry", Widget)
stub("device", { screen = {
    scaleBySize = function(_, n)
        return n
    end,
} })
local function grey(a)
    return { a = a, getColor8 = identity }
end
stub("ffi/blitbuffer", { Color8 = grey })
stub("lib/bookshelf_module_kit", {
    COLOR_PRIMARY = grey(0),
    COLOR_MUTED = grey(80),
    CARD_BG = grey(240),
    face = identity,
    radioRow = identity,
    withClose = identity,
    settingsReopen = function(ctx, dialog, fn)
        fn(ctx)
    end,
})
local Leaf = Widget:extend()
function Leaf:getSize()
    if self.text then
        return {
            w = math.min(self.max_width or math.huge, math.ceil(#self.text * self.face * 0.55)),
            h = math.ceil(self.face * 1.25),
        }
    end
    return { w = self.width, h = self.height }
end
function Leaf:free()
    self.freed = true
end
function Leaf:paintTo(bb, x, y)
    assert(not self.freed)
    local s = self:getSize()
    bb:bounds(x, y, s.w, s.h)
    bb.labels[#bb.labels + 1] = { self.text or self.file, x, y, s.w, s.h }
end
stub("lib/bookshelf_colour_text", Leaf)
stub("ui/widget/imagewidget", Leaf)
local function config()
    return {
        get = function(self, k, d)
            return self[k] or d
        end,
        set = function(self, k, v)
            self[k] = v
        end,
    }
end
-- Run the real picker callbacks before any live card is loaded. Neither
-- the catalog nor any deferred job may be touched by a thumbnail.
local Group = Widget:extend()
function Group:getSize()
    return { w = 44, h = 44 }
end
for _, kind in ipairs({ "verticalgroup", "horizontalgroup", "verticalspan", "horizontalspan" }) do
    stub("ui/widget/" .. kind, Group)
end
stub("lib/bookshelf_text_safe", { safe = identity })
local cards = require("ao3lib.bookshelf.modules")
local function unloaded()
    for _, name in ipairs({ "random", "distribution", "overview", "rankings", "statistics", "pool", "metadata" }) do
        assert(not package.loaded["ao3lib.bookshelf." .. name], name)
    end
end
unloaded()
assert(not package.loaded["ao3lib.bookshelf.charts"] and not package.loaded["ao3lib.bookshelf.previews"])
for name, card in pairs(cards) do
    local first = card.render({ preview = true, width = 180, height = 120 })
    local second = card.render({ surface = "picker", width = 180, height = 120 })
    assert(first and second and first ~= second)
    if name == "random" then
        assert(first[3].ao3_badges and second[3].ao3_badges)
    else
        assert(#first.children > 0 and #second.children > 0)
        first:free()
        second:free()
    end
end
unloaded()
assert(#jobs == 0 and reads == 0)
local mod = cards.distribution
local ctx = { width = 300, height = 160, config = config() }
local other = { width = 200, height = 200, config = config() }
local ratings = { "General Audiences", "Teen And Up Audiences", "Mature", "Explicit", "Not Rated" }
local categories = { { "Gen" }, { "F/M" }, { "M/M" }, { "F/F" }, { "M/M", "F/M" }, { "Other" }, {} }
for i = 1, 28 do
    books[i] = {
        filepath = i .. ".epub",
        _ao3_fields = {
            ao3_ratings = { ratings[math.min(5, math.ceil(i / 4))] },
            ao3_categories = categories[1 + (i - 1) % 7],
            ao3_warnings = i <= 14 and { "No Archive Warnings Apply" }
                or { "Creator Chose Not To Use Archive Warnings", "Violence" },
            ao3_completion = i <= 21 and { "complete" } or { "in_progress" },
        },
    }
end
local function paint(c)
    local chart = mod.render(c)
    local bb = { labels = {}, rects = {} }
    function bb:bounds(x, y, w, h)
        assert(x >= 0 and y >= 0 and x + w <= c.width and y + h <= chart:getSize().h)
    end
    function bb:paintRect(x, y, w, h, color)
        self:bounds(x, y, w, h)
        self.rects[#self.rects + 1] = { x, y, w, h, color.a }
    end
    chart:paintTo(bb, 0, 0)
    chart:free()
    assert(#bb.rects > 0)
    return bb
end
local function flush()
    assert(#jobs == 1)
    table.remove(jobs, 1)()
end
assert(mod.render(ctx).text == "Counting works…")
mod.render(other)
flush()
assert(reads == 1)
local preview = mod.render({ preview = true, width = 180, height = 120 })
assert(#preview.children == 8 and #jobs == 0 and reads == 1)
preview:free()
local rows = paint(ctx)
assert(#rows.rects == 5 and rows.labels[1][1]:find("ao3%-icons%-eink/"))
assert(rows.labels[9][1] == "NR" and math.abs(rows.rects[5][3] - 3 * rows.rects[1][3]) <= 1)
local screen = require("device").screen
screen.isColorEnabled = function()
    return true
end
local ring = paint(ctx)
assert(ring.labels[1][1]:find("ao3%-icons/"))
screen.isColorEnabled = function()
    return false
end
ctx.config.ao3_chart = "ring"
assert(ring.labels[11][1] == "28" and #ring.labels == 11)
mod.on_tap(ctx)
assert(ctx.config.ao3_chart == "grid" and not other.config.ao3_chart)
mod.show_settings(ctx)
shown.buttons[1][2].on_pick()
assert(ctx.config.ao3_dimension == 2)
local grid = paint(ctx)
assert(#grid.rects >= 107 and #grid.labels == 14)
assert(grid.labels[9][1]:find("category%-multi") and grid.labels[10][1] == "14%")
mod.on_tap(ctx)
ctx.config.ao3_dimension = 3
local cols = paint(ctx)
assert(cols.rects[1][5] == cols.rects[2][5])
assert(#cols.rects == 2 and cols.labels[4][1]:find("warning%-yes"))
mod.on_tap(ctx)
ctx.config.ao3_dimension = 4
local bar = paint(ctx)
assert(bar.rects[1][3] == 225 and bar.labels[2][1] == "75%")
mod.on_tap(ctx)
assert(ctx.config.ao3_chart == "rows" and reads == 1)
mod.on_tap(ctx)
for _, shape in ipairs({ { 420, 75 }, { 137, 275 }, { 200, 200 }, { 90, 90 }, { 301, 149 }, { 350 } }) do
    ctx.width, ctx.height = unpack(shape)
    for i = 1, 4 do
        ctx.config.ao3_dimension = i
        for j = 1, 5 do
            paint(ctx)
            mod.on_tap(ctx)
        end
    end
end
ctx.config.ao3_filter = { test = "only one" }
ctx.config.ao3_values = "count"
mod.render(ctx)
flush()
assert(paint(ctx).labels[3][1] == "1")
epoch = epoch + 1
books = { { _ao3_fields = {} } }
mod.render(other)
flush()
other.config.ao3_dimension = 4
assert(paint(other).labels[1][1] == "?")
epoch = epoch + 1
books = {}
mod.render(other)
flush()
assert(mod.render(other).text == "No matching AO3 works")

-- Publishing the AO3 catalog no longer bumps the native repository epoch.
local revision = 0
require("lib/bookshelf_sources").revision = function(id)
    assert(id == "ao3_downloaded")
    return revision
end
books = { { _ao3_fields = {} } }
revision = revision + 1
mod.render(other)
flush()
assert(paint(other).labels[1][1] == "?")
local warm_reads = reads
mod.render(other)
assert(#jobs == 0 and reads == warm_reads)
books = {}
revision = revision + 1
mod.render(other)
flush()
assert(mod.render(other).text == "No matching AO3 works")

-- A current shelf can have hundreds of non-AO3 books ahead of the first match.
stub("lib/bookshelf_tab_model", {
    getById = function(id)
        return { id = id }
    end,
    isShelves = function()
        return false
    end,
})
local sources = require("lib/bookshelf_sources")
sources.isPaged = function()
    return false
end
require("lib/bookshelf_book_repository").getBySource = function(src, filter, sort, offset, limit, opts)
    assert(opts.light_only and offset == 0 and src.kind == "recent")
    if limit == 300 then return { { filepath = "unrelated.pdf" } }, 301 end
    assert(limit == 301)
    return { { filepath = "last.epub" } }, 301
end
books = { { filepath = "first.epub" }, { filepath = "last.epub" } }
local matches = require("ao3lib.bookshelf.pool").books("recent", {})
assert(#matches == 1 and matches[1].filepath == "last.epub")

-- Rankings share the chart renderer and the per-card source/filter controls.
mod = cards.rankings
local Repo = require("lib/bookshelf_book_repository")
Repo.applyFilter = function(list, f)
    if f.test then return { list[3] } end
    if not f.statuses then return list end
    local out = {}
    for _, book in ipairs(list) do
        if f.statuses[book.status] then out[#out + 1] = book end
    end
    return out
end
books = {
    {
        status = "finished",
        lang = "English",
        _ao3_fields = {
            id = "1",
            wordcount = "1,200",
            ao3_fandoms = { "Beta", "Alpha", "alpha" },
        },
    },
    { status = "unread", lang = "Slovak", _ao3_fields = { id = "2", wordcount = "300", ao3_fandoms = { "Alpha" } } },
    { status = "reading", lang = "English", _ao3_fields = { id = "3", ao3_fandoms = { "Beta", "Alpha", "Gamma" } } },
}
ctx = { width = 300, height = 160, config = config() }
local function ranking()
    if mod.render(ctx).text then flush() end
    return paint(ctx)
end
local result = ranking()
assert(result.labels[2][1] == "Alpha" and result.labels[3][1] == "3")
assert(result.labels[5][1] == "Beta" and result.labels[6][1] == "2")
assert(result.rects[1][3] > result.rects[2][3])
local before = reads
mod.on_tap(ctx)
assert(ctx.config.ao3_chart == "table" and #paint(ctx).rects == 2)
mod.on_tap(ctx)
assert(ctx.config.ao3_chart == "podium" and #paint(ctx).rects == 5 and reads == before)
mod.on_tap(ctx)
ctx.config.ao3_metric = "words"
assert(ranking().labels[3][1] == "1,500")
ctx.config.ao3_metric = "kudos"
result = ranking()
assert(result.labels[2][1] == "Alpha" and result.labels[3][1] == "3", "Obsolete metrics fall back to works")
ctx.config.ao3_metric = "finished"
result = ranking()
assert(result.labels[2][1] == "Alpha" and result.labels[5][1] == "Beta")
ctx.config.ao3_metric = "unread"
assert(#ranking().labels == 3)
ctx.config.ao3_metric = "works"
ctx.config.ao3_group = "language"
assert(ranking().labels[3][1] == "2")
ctx.config.ao3_filter = { test = "only one" }
assert(ranking().labels[3][1] == "1")
ctx.config.ao3_filter = {}
ctx.config.ao3_group = "ao3_tags"
mod.render(ctx)
flush()
assert(mod.render(ctx).text == "No matching ranking data")
epoch = epoch + 1
books[1]._ao3_fields.ao3_tags = {}
for i = 1, 14 do
    books[1]._ao3_fields.ao3_tags[i] = string.rep("Long tag ", 8) .. i
end
ctx.config.ao3_limit = 10
ctx.height = 420
assert(#ranking().labels == 30)
for _, shape in ipairs({ { 420, 75 }, { 137, 275 }, { 200, 200 }, { 90, 90 }, { 301, 149 }, { 350 } }) do
    ctx.width, ctx.height = unpack(shape)
    for i = 1, 3 do
        paint(ctx)
        mod.on_tap(ctx)
    end
end

-- Small cards keep breathing room around table text and use one size for
-- all three podium numerals, independent of the height of each step.
ctx.width, ctx.height = 160, 120
ctx.config.ao3_limit = 5
ctx.config.ao3_chart = "table"
local tableRows = paint(ctx).labels
assert(#tableRows == 15 and tableRows[2][5] <= 18)
ctx.config.ao3_chart = "podium"
local podium = paint(ctx).labels
assert(podium[1][5] == podium[2][5] and podium[2][5] == podium[3][5])
assert(podium[5][5] <= 18)

-- Overview device-pixel layouts share this paint harness.
mod = cards.overview
ctx.config = config()
mod.render(ctx)
flush()
for _, shape in ipairs({ { 420, 75 }, { 137, 275 }, { 200, 200 }, { 90, 90 }, { 301, 149 }, { 350 } }) do
    ctx.width, ctx.height = unpack(shape)
    for cols = 0, 4 do
        ctx.config.ao3_columns = cols
        local overview = paint(ctx)
        if cols == 0 then assert(#overview.labels == 12) end
    end
end
