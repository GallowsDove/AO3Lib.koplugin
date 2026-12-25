dofile("tests/support/network.lua")
local WorkParser = require("ao3lib.ao3.work_parser")
local SeriesParser = require("ao3lib.ao3.series_parser")
local BookmarkParser = require("ao3lib.ao3.bookmark_parser")
local node = dofile("tests/support/html.lua").node
local stats = node(nil, "", {
    dt = { node(nil, "Words:"), node(nil, "Works:"), node(nil, "Complete:"), node(nil, "Bookmarks:") },
    dd = { node(nil, "1,234"), node(nil, "2"), node(nil, "Yes"), node(nil, "42") },
})
local meta = node(nil, "", {
    dt = {
        node(nil, "Creator:"),
        node(nil, "Series Begun:"),
        node(nil, "Series Updated:"),
        node(nil, "Description:"),
        node(nil, "Stats:"),
    },
    dd = {
        node(nil, "Writer", { a = { node({ href = "/users/Account/pseuds/Writer" }, "Writer") } }),
        node(nil, "2026-01-01"),
        node(nil, "2026-02-01"),
        node(nil, "<p>Series summary</p>"),
        node(nil, "stats"),
    },
    ["dd.words"] = { node(nil, "1,234") },
    ["dd.works"] = { node(nil, "2") },
    ["dl.stats"] = { stats },
})
local series_info = SeriesParser.parseSeriesDetails(
    node(nil, "", { ["h2.heading"] = { node(nil, "A &amp; B") }, ["dl.series.meta"] = { meta } }),
    12
)
assert(
    series_info.title == "A & B"
        and series_info.author == "Writer"
        and series_info.summary:find("Series summary", 1, true)
)
assert(
    series_info.work_count == "2"
        and series_info.words == "1,234"
        and series_info.complete == "Yes"
        and series_info.begun == "2026-01-01"
)
assert(series_info.bookmarks == "42")
assert(series_info.authors[1].username == "Account" and series_info.authors[1].pseud == "Writer")
local empty_stats =
    node(nil, "", { dt = { node(nil, "Works:"), node(nil, "Complete:") }, dd = { node(nil, "2"), node(nil, "No") } })
local empty_meta = node(nil, "", { ["dl.stats"] = { empty_stats } })
local no_bookmarks = SeriesParser.parseSeriesDetails(
    node(nil, "", { ["h2.heading"] = { node(nil, "Empty") }, ["dl.series.meta"] = { empty_meta } }),
    13
)
assert(no_bookmarks.bookmarks == "0")
local unknown = SeriesParser.parseSeriesDetails(
    node(nil, "", { ["h2.heading"] = { node(nil, "Unknown") }, ["dl.series.meta"] = { node() } }),
    14
)
assert(unknown.bookmarks == nil, "Missing stats must not be treated as zero")
local function membership(id, title, position)
    local link = node({ href = "/series/" .. id }, title)
    return node(
        nil,
        (position and "Part <strong>" .. position .. "</strong> of " or "")
            .. '<a href="/series/'
            .. id
            .. '">'
            .. title
            .. "</a>",
        { a = { link } }
    )
end
local a = membership(12, "Salt &amp; <em>Sea</em>", "2")
local b = membership(34, "Companion stories", "1.5")
local title = node({ href = "/works/123" }, "Story")
local author = node({ href = "/users/ActualAccount/pseuds/Pseud" }, "Pseud")
local listing = node(
    nil,
    "",
    { ["h4.heading > a"] = { title }, ["ul.series > li"] = { a, b, a }, [".heading > a[rel='author']"] = { author } }
)
local work = assert(WorkParser.parseWorkElement(listing))
assert(work.author_accounts[1] == "ActualAccount" and work.author == "Pseud")
assert(#work.series == 2 and work.series[1].id == 12)
assert(work.series[1].title == "Salt & Sea" and work.series[1].position == "2")
assert(work.series[2].position == "1.5")
local page =
    node(nil, "", { ["#workskin .title"] = { title }, [".title"] = { title }, ["dd.series .position"] = { a, b } })
local detail = WorkParser.parseWorkPage(page)
assert(#detail.series == 2 and detail.series[2].title == "Companion stories")
local without = WorkParser.parseWorkElement(node(nil, "", { ["h4.heading > a"] = { title } }))
assert(#without.series == 0)
local fallback = WorkParser.parseWorkSeries(node(nil, "", { ["dd.series"] = { membership(56, "Unnumbered stories") } }))
assert(#fallback == 1 and fallback[1].position == nil)
-- The full result count also comes from bookmark and history headings.
local function countRoot(title)
    return node(nil, "", { ["#main"] = { node(nil, "main") }, ["#main > h3"] = { node(nil, title) } })
end
assert(WorkParser.parseWorkSearchResults(countRoot("2,467 Found")).total == 2467)
assert(BookmarkParser.parseUserBookmarks(countRoot("1 - 20 of 247 Bookmarks")).total == 247)
assert(WorkParser.parseAccountHistory(countRoot("History (1,023)")).total == 1023)
assert(WorkParser.parseAccountHistory(countRoot("History")).total == -1)
local missing = node(nil, "", {
    ["#main"] = { node(nil, "main") },
    ["#main > h3"] = { node(nil, "2 Found") },
    ["li.work"] = { node(nil, "unavailable"), listing },
})
local slots = WorkParser.parseWorkSearchResults(missing)
assert(#slots == 2 and slots[1].is_unavailable and slots[2].id == 123)
-- Render through the real work browser, including older records with no series.
local Browser = require("ao3lib.ui.work_browser")
local no_bookmark_html, no_bookmark_actions = require("ao3lib.ui.series_renderer").seriesHTML(no_bookmarks, function()
    error("zero bookmarks")
end)
assert(no_bookmark_html:find("0 Bookmarks", 1, true) and #no_bookmark_actions == 0)
local WorkModel = require("ao3lib.ui.work_model")
local WorkRenderer = require("ao3lib.ui.work_renderer")
work.words = "1200"
work.language = "English"
local model = WorkModel.new(Browser, work)
assert(model.series.text == "#2 Salt & Sea; #1.5 Companion stories" and model.series.callback)
local html = WorkRenderer.html(work, model)
assert(html:find("#2 Salt &amp; Sea; #1.5 Companion stories", 1, true))
assert(html:find("English", 1, true) and html:find("1,200", 1, true))
assert(not WorkModel.new(Browser, without).series)
work.series = fallback
assert(WorkModel.new(Browser, work).series.text == "Unnumbered stories")
work.series = nil
assert(not WorkModel.new(Browser, work).series)
print(
    "PASS: series in work listings and full metadata; multiple memberships; positions; HTML decoding; absent/older metadata"
)

local function listingEntry(href, attributes)
    local link = node({ href = href }, "Story series")
    if attributes == false then link.attributes = nil end
    return node(nil, "", { [".heading > a"] = { link } })
end
local series = SeriesParser.parseUserSeriesPage(node(nil, "", {
    ["#main"] = { node() },
    ["li.series"] = {
        listingEntry(nil),
        listingEntry("/series/12"),
        listingEntry(nil, false),
        listingEntry("/series/123bad"),
        listingEntry("/users/Writer"),
        listingEntry("https://archiveofourown.org/series/34?view_adult=true"),
    },
}))
assert(#series == 2 and series[1].id == 12 and series[2].id == 34)
assert(series[1].title == "Story series" and not series[1].author and series[1].work_count == 0)
print("PASS: malformed series links do not hide valid entries on the same page")
