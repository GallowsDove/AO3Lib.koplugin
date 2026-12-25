-- Run from the plugin directory: luajit tests/test_bookshelf_overview.lua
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
local job, shown
stub("ui/uimanager", {
    scheduleIn = function(_, _, fn)
        assert(not job)
        job = fn
    end,
    show = function(_, d)
        shown = d
    end,
    close = function()
        shown = nil
    end,
})
local Widget = {
    new = function(_, t)
        return t
    end,
}
for _, id in ipairs({ "menu", "buttondialog", "sortwidget", "notification" }) do
    stub("ui/widget/" .. id, Widget)
end
stub("lib/bookshelf_module_kit", { radioRow = identity, withClose = identity })
stub("lib/bookshelf_filter", {
    signature = function(f)
        return f.only or ""
    end,
    summary = function()
        return "None"
    end,
})
stub("ao3lib.bookshelf.charts", {
    message = function(_, text)
        return text
    end,
    overview = function(_, cells, cols, labels)
        local result = { cols = cols, labels = labels }
        for i, item in ipairs(cells) do
            result[i] = item.value
            result[item.label] = item.value
        end
        return result
    end,
})
local Metadata = require("ao3lib.bookshelf.metadata")
local books = {}
local function book(id, status, words, chapters, author)
    local f = Metadata.fromWork({
        id = id,
        wordcount = words,
        chapters = chapters,
        authors = { author },
        fandoms = { "X", "x" },
        relationships = { "A/B" },
        series = { { id = 10 }, { id = 20 } },
    })
    books[id] = { filepath = id .. ".epub", _status = status, _ao3_fields = f }
end
book(1, "finished", "6,000", "3/3", "A")
book(2, "reading", "3,000", "2/?", "B")
book(3, "unread", "9,000", "1/1", "a")
stub("lib/bookshelf_sources", {
    list = function()
        return books
    end,
})
local epoch = 0
local repo = {
    cacheEpoch = function()
        return epoch
    end,
    applyFilter = function(input, f)
        local out = {}
        for i, b in ipairs(input) do
            if (not f.only or i == f.only) and (not f.statuses or f.statuses[b._status]) then out[#out + 1] = b end
        end
        return out
    end,
}
stub("lib/bookshelf_book_repository", repo)
local mod = require("ao3lib.bookshelf.overview")
local cfg = {
    get = function(self, k, d)
        if self[k] ~= nil then return self[k] end
        return d
    end,
    set = function(self, k, v)
        self[k] = v
    end,
}
local ctx = { config = cfg }
local function render(keys)
    cfg.ao3_metrics = keys
    local result = mod.render(ctx)
    if job then
        local fn = job
        job = nil
        fn()
        result = mod.render(ctx)
    end
    return result
end
local v = render()
assert(v[1] == "3" and v[2] == "18K" and v[3] == "6" and v[4] == "2" and v[5] == "1" and v[6] == "1")
mod.on_tap(ctx)
assert(mod.render(ctx).Words == "18,000" and not job)
v = render({
    "median",
    "longest",
    "shortest",
    "average",
    "per_chapter",
    "series",
    "complete",
    "in_progress",
    "oneshots",
})
assert(table.concat(v, "|") == "6,000|9,000|3,000|6,000|3,000|2|2|1|1")
local progress = 0
stub("ao3lib.library.history", {
    revision = function()
        return progress
    end,
    getProgress = function(_, count)
        return { total = count, chapters_read = progress == 0 and 1 or 0 }
    end,
})
v = render({ "kudos", "comments", "bookmarks", "hits" })
assert(#v == 6 and v.Works == "3")
v = render({ "kudos", "comments", "bookmarks", "hits", "unread_chapters", "unread", "finished" })
assert(table.concat(v, "|") == "3|1|1")
progress = progress + 1
assert(render(cfg.ao3_metrics)[1] == "6")
repo.timeLeftMinutes = function(fp)
    if fp == "2.epub" then return 7 end
end
repo._sidecarMd5 = identity
repo._bookPace = function(fp)
    assert(fp ~= "3.epub")
    if fp == "1.epub" then return 100, 50, 600 end
end
local time = { "remaining", "pace" }
v = render(time)
assert(v[1] == "37 min" and v[2] == "300")
cfg.ao3_filter = { only = 3 }
assert(render(time)[1] == "30 min") -- pace from outside the unread-only selection
cfg.ao3_filter = {}
epoch = epoch + 1
repo._bookPace = nil
v = render(time)
assert(v[1] == "43 min" and v[2] == "—")
cfg.ao3_wpm = 150
assert(mod.render(ctx)[1] == "1h 07m" and not job)
epoch = epoch + 1
repo.timeLeftMinutes = nil
repo.readProgress = function(fp)
    assert(fp == "2.epub")
    return 0.5
end
assert(render(time)[1] == "1h 10m")
cfg.ao3_metrics = { "works", "words" }
mod.show_settings(ctx)
shown.buttons[1][2].callback()
shown.item_table[1], shown.item_table[2] = shown.item_table[2], shown.item_table[1]
shown.callback()
assert(cfg.ao3_metrics[1] == "words")
mod.show_settings(ctx)
shown.buttons[1][1].callback()
shown.updateItems = function() end
shown:onMenuSelect(shown.item_table[2])
assert(#cfg.ao3_metrics == 1 and cfg.ao3_metrics[1] == "works")
shown:onMenuSelect(shown.item_table[1])
assert(#cfg.ao3_metrics == 1 and shown.text == "Keep at least one metric")
