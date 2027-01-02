-- Run from the plugin directory: luajit tests/test_bookshelf_random.lua
package.path = "./?.lua;" .. package.path
package.loaded.logger = {}
local function stub(name, value)
    package.loaded[name] = value
end
local function identity(v)
    return v
end
local store, jobs, shown, books = {}, {}, nil, {}
local prefix = "micromodule_ao3_random_"
stub("gettext", identity)
stub("lib/bookshelf_settings_store", {
    read = function(k, d)
        return store[k] or d
    end,
    save = function(k, v)
        store[k] = v
    end,
})
stub("ui/uimanager", {
    scheduleIn = function(_, _, fn)
        jobs[#jobs + 1] = fn
    end,
    show = function(_, d)
        shown = d
    end,
    close = function()
        shown = nil
    end,
})
local widget = {
    new = function(_, t)
        return t
    end,
}
for _, id in ipairs({
    "horizontalgroup",
    "horizontalspan",
    "verticalgroup",
    "verticalspan",
    "textboxwidget",
    "buttondialog",
}) do
    stub("ui/widget/" .. id, widget)
end
stub("lib/bookshelf_colour_text", widget)
stub("lib/bookshelf_fonts", {
    getFace = function()
        return {}
    end,
})
stub("lib/bookshelf_text_safe", { safe = identity })
stub("lib/bookshelf_start_menu_modules", {})
stub("lib/bookshelf_module_kit", {
    sc = function()
        return identity
    end,
    shape = function()
        return "square"
    end,
    radioRow = identity,
    withClose = identity,
    settingsReopen = function(ctx, _, fn)
        fn(ctx)
    end,
})
stub("device", { screen = {
    scaleBySize = function(_, n)
        return n
    end,
} })
stub("ao3lib.bookshelf.badges", {
    provider = function(b, w, h)
        assert(w == h)
        return { square = b.filepath }
    end,
})
stub("lib/bookshelf_sources", {
    list = function(id)
        assert(id == "ao3_downloaded")
        return books
    end,
    isPaged = function(id)
        return id == "remote"
    end,
})
stub("lib/bookshelf_tab_model", {
    isShelves = function()
        return false
    end,
    getById = function(id)
        return { source = { kind = id } }
    end,
})
stub("lib/bookshelf_book_repository", {
    cacheEpoch = function()
        return 1
    end,
    getBySource = function(src, _, _, _, _, opts)
        assert(src.kind == "recent" and opts.light_only)
        return { { filepath = "a.epub" }, { filepath = "other.pdf" } }
    end,
    applyFilter = function(rows, f)
        local out = {}
        for _, b in ipairs(rows) do
            if (not f.statuses or f.statuses[b.status]) and (not f.ao3_fandoms or f.ao3_fandoms[b.fandom]) then
                out[#out + 1] = b
            end
        end
        return out
    end,
})
stub("lib/bookshelf_filter", {
    summary = function()
        return "1"
    end,
    dimSummary = function()
        return "Any"
    end,
})
stub("util", {
    tableDeepCopy = function(t)
        return { statuses = t.statuses }
    end,
})
stub("lib/bookshelf_chip_editor", {
    _pickMultiFilter = function(_, draft, key, done)
        assert(key == "ao3_fandoms" and draft.source.kind == "ao3_downloaded")
        draft.filter[key] = { B = true }
        done()
    end,
})
stub("libs/libkoreader-lfs", {
    attributes = function()
        return "file"
    end,
})
stub("apps/reader/readerui", {})
local mod = require("ao3lib.bookshelf.modules").random
assert(not package.loaded["ao3lib.bookshelf.random"])
local previews, opened = 0, nil
local ctx = {
    width = 200,
    bw = {
        _previewBook = function(self, b)
            previews = previews + 1
            self._preview_book = b
        end,
        _openBook = function(_, b)
            opened = b.filepath
        end,
    },
}
local function roll()
    mod.render(ctx)
    mod.render(ctx)
    assert(#jobs == 1)
    table.remove(jobs, 1)()
    return mod.render(ctx)
end
books = {
    { filepath = "a.epub", title = "A", status = "unread", fandom = "A" },
    { filepath = "b.epub", title = "B", status = "unread", fandom = "B" },
    { filepath = "c.epub", title = "C", status = "finished", fandom = "B" },
}
assert(mod.keep_open())
local wide = { width = 300, height = 32, shape = "wide" }
local loading = mod.render(wide)
assert(loading[1].width == 32 and loading[3][1].width == 260)
local first = roll()[4].square
local row = mod.render(wide)
assert(#row[3] == 2 and row[3][1].text == mod.render(ctx)[1].text)
assert(row[1].square == first and row[2].width == 8)
assert(row[3][1].width == 260 and row[3][2].max_width == 260)
assert(mod.render({ width = 100, height = 220, shape = "tall" })[4].square == first)
assert(first ~= "c.epub" and mod.render(ctx)[4].square == first)
mod.show_settings(ctx)
assert(shown.buttons[4][1].active)
shown.buttons[5][1].on_pick()
assert(mod.render(ctx)[1].square == first)
shown.buttons[5][2].on_pick()
assert(mod.render(wide)[4].square == first)
shown.buttons[4][1].on_pick()
assert(mod.render(wide)[1].square == first and mod.render(ctx)[4].square == first)
mod.on_tap(ctx)
assert(ctx.bw._preview_book.filepath == first and roll()[4].square ~= first)
mod.show_settings(ctx)
shown.buttons[2][1].callback()
shown.buttons[4][1].callback()
assert(store[prefix .. "filter"].ao3_fandoms.B)
-- Once Bookshelf offers separate lists the same widget opens the set editor.
require("lib/bookshelf_filter").dimKeys = function(key)
    return { key, key .. "_all", key .. "_not" }
end
require("lib/bookshelf_chip_editor")._pickSetsFilter = function(_, draft, key, done)
    assert(key == "ao3_fandoms" and draft.source.kind == "ao3_downloaded")
    draft.filter[key] = { B = true }
    draft.filter[key .. "_not"] = { C = true }
    done()
end
shown.buttons[4][1].callback()
assert(store[prefix .. "filter"].ao3_fandoms_not.C)
assert(roll()[4].square == "b.epub")
mod.on_tap(ctx)
local count = previews
assert(roll()[4].square == "b.epub")
mod.on_tap(ctx)
assert(previews == count)
store[prefix .. "scope"] = "chip"
assert(roll().text == "No matching AO3 works")
store.active_chip = "remote"
assert(roll().text == "No matching AO3 works")
store.active_chip = "recent"
store[prefix .. "filter"] = {}
store[prefix .. "tap"] = "open"
assert(not mod.keep_open() and roll()[4].square == "a.epub")
mod.on_tap(ctx)
assert(opened == "a.epub")

-- The repository epoch stays fixed while discovery publishes the first work.
local revision = 0
require("lib/bookshelf_sources").revision = function(id)
    assert(id == "ao3_downloaded")
    return revision
end
books = {}
assert(roll().text == "No matching AO3 works")
books = { { filepath = "a.epub", title = "A", status = "unread" } }
revision = revision + 1
assert(roll()[4].square == "a.epub")
assert(mod.render(ctx)[4].square == "a.epub" and #jobs == 0)
books = {}
revision = revision + 1
assert(roll().text == "No matching AO3 works")

assert(not package.loaded["ao3lib.library.history"])
local progress = 0
stub("ao3lib.library.history", {
    revision = function()
        return progress
    end,
})
store[prefix .. "filter"] = { ao3_unread = { unread = true } }
assert(roll().text == "No matching AO3 works")
progress = progress + 1
assert(roll().text == "No matching AO3 works")
assert(mod.render(ctx).text == "No matching AO3 works" and #jobs == 0)

for _, choice in ipairs({ { 5, 1 }, { 5, 2 }, { 4, 1 } }) do
    mod.show_settings(ctx)
    shown.buttons[choice[1]][choice[2]].on_pick()
    package.loaded["ao3lib.bookshelf.random"] = nil
    assert(not package.loaded["ao3lib.bookshelf.random"])
    mod.show_settings(ctx)
    assert(shown.buttons[choice[1]][choice[2]].active)
end
