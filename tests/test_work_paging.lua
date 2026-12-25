dofile("tests/support/network.lua")
dofile("tests/support/rendered.lua")
local Paging = require("ao3lib.ao3.work_paging")
local View = require("ao3lib.ui.work_view")
local Browser = require("ao3lib.ui.work_browser")
local Config = package.loaded["ao3lib.core.config"]
local function batch(page, total)
    local works = { total = total }
    for i = (page - 1) * 20 + 1, math.min(page * 20, total) do
        works[#works + 1] = { id = i, title = "Work " .. i }
    end
    return works
end
local requested = {}
local first = batch(1, 247)
local nextBatch = function()
    error("Numbered navigation must never walk intermediate pages")
end
local fail = false
Paging.attach(first, nextBatch, function(page)
    requested[#requested + 1] = page
    if fail then return nil end
    return batch(page, 247)
end)
local pager = Paging.get(nextBatch)
local pending, presented = nil, {}
local ctx = {
    works = first,
    fetch = nextBatch,
    index = 1,
    network = function(fn)
        pending = fn
    end,
    model = function(work)
        return require("ao3lib.ui.work_model").new(Browser, work)
    end,
    present = function(state)
        presented[#presented + 1] = state.index
    end,
}
local state = View.new(ctx)
state:render()
assert(state:pageCount() == 247)
local overview_first = batch(1, 247)
local overview_fetch = function() end
local overview_requests = {}
Paging.attach(overview_first, overview_fetch, function(page)
    overview_requests[#overview_requests + 1] = page
    return batch(page, 247)
end)
local overview = View.new({
    works = overview_first,
    fetch = overview_fetch,
    series_info = { title = "Series", summary = "Overview" },
    network = function(fn)
        fn()
    end,
    model = ctx.model,
    present = function(_, html, _, rows)
        if rows[1] and rows[1][1] == "Series" then assert(html:find("Overview", 1, true)) end
    end,
})
overview:render()
assert(overview:pageCount() == 248 and overview.index == 1)
overview:next()
assert(overview.index == 2 and overview.works[1].id == 1)
overview:goTo(22)
assert(overview.index == 22 and overview_requests[1] == 2 and overview.works[21].id == 21)
overview:goTo(248)
assert(overview.index == 248 and overview_requests[2] == 13)
overview:goTo(1)
assert(overview.index == 1)
local empty_overview =
    View.new({ works = { total = 0 }, series_info = { title = "Empty" }, model = ctx.model, present = function() end })
assert(empty_overview:pageCount() == 1)
empty_overview:next()
assert(empty_overview.index == 1)
local bookmark_opened
local collection_plugin = {
    getBookmarksFromCollection = function(_, id)
        assert(id == "example")
        return true, {}, nil
    end,
    onShowFanficBrowser = function()
        bookmark_opened = true
    end,
}
local collection_actions
local collection_view = View.new({
    works = { total = 0 },
    collection_info = { id = "example", title = "Collection", work_count = 0, bookmark_count = 9 },
    plugin = collection_plugin,
    model = ctx.model,
    network = function(fn)
        fn()
    end,
    present = function(_, html, actions, rows)
        collection_actions = actions
        assert(html:find("9 Bookmarks", 1, true) and rows[1][1] == "Collection")
    end,
})
collection_view:render()
assert(collection_view:pageCount() == 1 and #collection_actions >= 1)
collection_actions[#collection_actions]()
assert(bookmark_opened)
state:goTo(123)
assert(state.index == 1 and #requested == 0 and pending, "Jump must retain the current work while connecting")
pending()
pending = nil
assert(state.index == 123 and #requested == 1 and requested[1] == 7)
state:goTo(124)
assert(state.index == 124 and #requested == 1, "Neighbour in a cached batch fetched again")
state:goTo(1)
assert(state.index == 1 and #requested == 1)
state:goTo(247)
pending()
pending = nil
assert(state.index == 247 and #requested == 2 and requested[2] == 13)
state:next()
assert(not pending and #requested == 2, "Next fetched past the last work")
state:previous()
assert(state.index == 246)
fail = true
state:goTo(60)
pending()
pending = nil
assert(state.index == 246, "Failure moved away from the current work")
fail = false
state:goTo(60)
pending()
pending = nil
assert(state.index == 60 and requested[#requested] == 3, "Retry skipped the requested result page")
local before = #requested
state:goTo(248)
state:goTo(0)
state:goTo(1.2)
assert(#requested == before and not pending)
-- Closing or superseding a pending connection must not issue a request.
state:goTo(80)
local abandoned = pending
pending = nil
state:goTo(1)
abandoned()
assert(state.index == 1 and #requested == before)
state:goTo(80)
state.closed = true
pending()
pending = nil
assert(#requested == before)
-- Native KeyValuePage:new invokes _populateItems during init; the headless
-- class adapter must do the same for this paged information window.
local Base = package.loaded["ui/widget/keyvaluepage"]
local baseNew = Base.new
Base.new = function(class, args)
    local window = baseNew(class, args)
    if class.goToPage then window:_populateItems() end
    return window
end
Browser.generateTable = function()
    error("Formatted browsing must not build legacy rows")
end

-- A saved legacy view preference must still use the rendered browser and
-- retain direct jumps and the numbered cache.
Config.readSetting = function(_, key, default)
    if key == "formatted_work_view" then return false end
    return default
end
local plugin = { menu_stack = {} }
local formatted = Browser:show(
    {},
    first,
    nextBatch,
    function() end,
    function() end,
    function() end,
    plugin,
    nil,
    { index = 123 }
)
assert(formatted.index == 123 and formatted.window.page_buttons[3].text == "Page 123 of 247")
formatted.window.page_buttons[3].hold_input.callback("247")
assert(formatted.index == 247 and #requested == before)
local series_view = Browser:show(
    {},
    overview_first,
    overview_fetch,
    function() end,
    function() end,
    function() end,
    plugin,
    "Series",
    { series_info = { title = "Series", summary = "Series summary" } }
)
assert(series_view.index == 1 and series_view:pageCount() == 248 and series_view.window.rows[1][1] == "Series")
series_view:next()
assert(series_view.index == 2 and series_view.window.html:find("Work 1", 1, true))
-- Snapshot query parameters when registering a native search fetcher.
local Fanfic = require("main")
local client = package.loaded["ao3lib.ao3.client"]
local calls = {}
client.searchByParameters = function(_, params, page)
    calls[#calls + 1] = { query = params.query, sort = params.sort, page = page or 1 }
    return { success = true, works = batch(page or 1, 247) }
end
local query = { query = "dragons", sort = "kudos" }
local ok, works, fetch = Fanfic:executeSearch(query)
assert(ok and #calls == 1)
query.query = "changed"
query.sort = "updated"
assert(Paging.get(fetch):load(123).id == 123 and #calls == 2)
assert(calls[2].page == 7 and calls[2].query == "dragons" and calls[2].sort == "kudos")
-- Numbered requests must not advance the original sequential iterator.
fetch()
assert(calls[3].page == 2)
print(
    "PASS: full counts; direct remote batch jumps; sparse cache shared across views; no intermediate loads; query snapshots; failures/retry; cancellation; boundaries; sequential iterator isolation"
)

-- A sparse cached page must not inflate the count when AO3 does not supply it.
local unknownFirst = batch(1, 20)
unknownFirst.total = nil
local unknownFetch = function() end
local unknownCalls = 0
Paging.attach(unknownFirst, unknownFetch, function(page)
    unknownCalls = unknownCalls + 1
    assert(page == 2)
    local works = batch(2, 35)
    works.total = nil
    return works
end)
local unknown = View.new({
    works = unknownFirst,
    fetch = unknownFetch,
    index = 20,
    model = ctx.model,
    present = function() end,
    network = function(fn)
        fn()
    end,
})
unknown:next()
assert(unknown.index == 21 and unknown:pageCount() == 35 and unknownCalls == 1)

-- A single full tag batch can be the last one even without a heading count.
local terminal = batch(1, 20)
terminal.total, terminal.last_page = nil, true
local function noMore()
    error("Fetched past the last tag result")
end
Paging.attach(terminal, noMore, noMore)
local tagView = Browser:show(
    {},
    terminal,
    noMore,
    function() end,
    function() end,
    function() end,
    plugin,
    "Tag",
    { index = 20 }
)
assert(tagView.window.page_buttons[3].text == "Page 20 of 20")
assert(tagView.window.page_buttons[4].enabled == false)
tagView:next()
assert(tagView.index == 20)

-- Completely hiding a work still leaves its slot in the numbered AO3 cache.
local readSetting = Config.readSetting
Config.readSetting = function(self, key, default)
    if key == "hide_muted_works" then return true end
    return readSetting(self, key, default)
end
local mute_cache = require("ao3lib.ao3.mute_cache")
local mute_pending = false
mute_cache.pending = function()
    return mute_pending
end
mute_cache.match = function(work)
    return (work.id == 1 or (work.id >= 3 and work.id <= 40) or work.id >= 45) and { "MutedWriter" } or {}
end
local mutedFirst = batch(1, 46)
local mutedFetch = function()
    error("Expected numbered paging")
end
local mutedRequests = {}
local failBatch = true
Paging.attach(mutedFirst, mutedFetch, function(page)
    mutedRequests[#mutedRequests + 1] = page
    if failBatch then return nil end
    return batch(page, 46)
end)
local html
local muted = View.new({
    works = mutedFirst,
    fetch = mutedFetch,
    mutes = true,
    model = ctx.model,
    present = function(_, content)
        html = content
    end,
    network = function(fn)
        pending = fn
    end,
})
mute_pending = true
muted:render()
assert(html:find("Loading muted accounts", 1, true) and not html:find("Work 1", 1, true))
mute_pending = false
muted:render()
assert(muted.index == 2 and muted:pageCount() == 46)
muted:next()
pending()
pending = nil
assert(muted.index == 2 and mutedRequests[1] == 2)
failBatch = false
muted:next()
pending()
pending = nil
assert(muted.index == 41 and mutedRequests[2] == 2 and mutedRequests[3] == 3)
muted:previous()
assert(muted.index == 2 and not pending)
muted:goTo(20)
assert(muted.index == 41 and not pending)
muted:goTo(46, false, -1)
assert(muted.index == 44 and not pending)
muted:next()
assert(muted.index == 44 and not pending)
muted:goTo(1, false, 1)
assert(muted.index == 2 and not pending)

local allMuted = View.new({
    works = { { id = 1 } },
    mutes = true,
    model = ctx.model,
    present = function(_, content)
        html = content
    end,
})
allMuted:render()
assert(allMuted.no_visible_works and html:find("No visible works.", 1, true))
local mutedSeries = View.new({
    works = { { id = 1 }, { id = 2, title = "Visible work" } },
    series_info = { title = "Series" },
    mutes = true,
    model = ctx.model,
    present = function() end,
})
mutedSeries:render()
assert(mutedSeries.index == 1)
mutedSeries:next()
assert(mutedSeries.index == 3)
mutedSeries:previous()
assert(mutedSeries.index == 1)
local downloaded = View.new({
    works = { { id = 1, title = "Downloaded work" } },
    model = ctx.model,
    present = function(_, content)
        html = content
    end,
})
downloaded:render()
assert(html:find("Downloaded work", 1, true))
print("PASS: completely hidden works are skipped across batches, jumps and failures without changing AO3 counts")
