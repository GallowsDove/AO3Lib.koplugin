dofile("tests/test_failures.lua")
local Parser = require("ao3lib.ao3.parser")
local WorkParser = require("ao3lib.ao3.work_parser")
local BookmarkParser = require("ao3lib.ao3.bookmark_parser")
local function node(content, attrs, selectors)
    return {
        attributes = attrs or {},
        getcontent = function()
            return content or ""
        end,
        select = function(_, s)
            return (selectors or {})[s] or {}
        end,
    }
end
local title = node("Story", { href = "/works/123" })
local toggle =
    node("Show warnings", { href = "/tags/show_hidden?creation_id=123&amp;creation_type=Work&amp;tag_type=warnings" })
local symbol = node("", { title = "Graphic Depictions Of Violence, Major Character Death" })
local hidden = node("", nil, {
    ["h4.heading > a"] = { title },
    [".tags > .warnings strong > a"] = { toggle },
    [".required-tags .warnings"] = {
        symbol,
    },
})
local work = WorkParser.parseWorkElement(hidden)
assert(#work.warnings == 0 and work.warnings_hidden)
local localized = node("Afficher les avertissements", toggle.attributes)
assert(#Parser.parseArchiveWarnings(hidden, { localized }) == 0)
local visible = node("No Archive Warnings Apply", { href = "/tags/No%20Archive%20Warnings%20Apply/works" })
local warnings = Parser.parseArchiveWarnings(hidden, { visible, visible })
assert(#warnings == 1 and warnings[1] == "No Archive Warnings Apply", "Visible tags take precedence over symbols")
assert(
    #Parser.parseArchiveWarnings(node(), { toggle }) == 0,
    "Missing data must stay unknown rather than becoming a reveal label"
)
local detail =
    node("", nil, { ["#workskin .title"] = { title }, [".title"] = { title }, [".warning > ul a"] = { visible } })
assert(WorkParser.parseWorkPage(detail).warnings[1] == "No Archive Warnings Apply")
local tags = node(
    "",
    nil,
    { a = { node("Fluff, with a comma", { href = "/tags/fluff" }), node("Comfort", { href = "/tags/comfort" }) } }
)
local detail_tags =
    node("", nil, { ["#workskin .title"] = { title }, [".title"] = { title }, [".freeform > ul"] = { tags } })
local exact = WorkParser.parseWorkPage(detail_tags)
assert(
    #exact.tag_names == 2 and exact.tag_names[1] == "Fluff, with a comma" and exact.tag_names[2] == "Comfort",
    "Work metadata must retain individual tags, including commas in a name"
)
local freeform = node("Show additional tags", { href = "/tags/show_hidden?creation_id=123&tag_type=freeforms" })
local tagset = node("", nil, { a = { freeform } })
local both = node("", nil, {
    ["h4.heading > a"] = { title },
    [".tags > .warnings strong > a"] = { toggle },
    [".tags > .freeforms"] = { tagset },
})
local hidden_work = WorkParser.parseWorkElement(both)
assert(hidden_work.tags_hidden and hidden_work.warnings_hidden)
local bookmark_user = node("", nil, {
    ["h5.byline a"] = { node("Reader") },
    ["p.datetime"] = { node("24 Nov 2026") },
    ["blockquote.notes"] = { node("<p>First note</p><p>Second note</p>") },
    ["ul.tags a.tag"] = { node("Tag, with comma"), node("Favorite") },
    ["ul.meta a"] = {
        node("Collection", { href = "/collections/example" }),
        node("Favorite", { href = "/tags/favorite/bookmarks" }),
    },
})
local bookmark_element = node(
    "",
    nil,
    { ["h4.heading > a"] = { title }, ["div.user.module"] = { bookmark_user }, ["p.status span.rec"] = { node("Rec") } }
)
local bookmark_root = node("", nil, { ["#main"] = { node() }, ["li.bookmark"] = { bookmark_element } })
local bookmarked = BookmarkParser.parseUserBookmarks(bookmark_root)[1]
assert(bookmarked.bookmark.bookmarker == "Reader" and bookmarked.bookmark.date == "24 Nov 2026")
assert(bookmarked.bookmark.status == "rec" and bookmarked.bookmark.tags[1] == "Tag, with comma")
assert(bookmarked.bookmark.collections[1] == "Collection" and bookmarked.bookmark.notes:find("Second note", 1, true))
assert(bookmarked.tag_names and #bookmarked.tag_names == 0, "Bookmark tags must not become work tags")
local detail_hidden = node("", nil, {
    ["#workskin .title"] = { title },
    [".title"] = { title },
    [".warning > ul a"] = { toggle },
    [".freeform > ul"] = {
        tagset,
    },
})
assert(WorkParser.parseWorkPage(detail_hidden).tags_hidden and WorkParser.parseWorkPage(detail_hidden).warnings_hidden)
dofile("tests/test_network.lua")
local Browser = require("ao3lib.ui.work_browser")
local rows = Browser:generateTable({}, { work }, function() end, function() end)
local html = require("ao3lib.ui.work_view").html(work, rows)
assert(not html:find("Graphic Depictions Of Violence", 1, true) and html:find("Show warnings", 1, true))
local bookmark_rows = Browser:generateTable({}, { bookmarked }, function() end, function() end)
local bookmark_html = require("ao3lib.ui.work_view").html(bookmarked, bookmark_rows)
assert(
    bookmark_html:find("Reader", 1, true)
        and bookmark_html:find("Recommendation", 1, true)
        and bookmark_html:find("Tag, with comma", 1, true)
        and bookmark_html:find("Second note", 1, true)
)
assert(#bookmark_rows == 15, "Bookmark details must preserve list pagination")
local summary
for _, row in ipairs(bookmark_rows) do
    if row[1] == "     Summary:" then summary = row end
end
assert(summary and summary[2]:find("Bookmark tags:", 1, true) and summary.callback)
print(
    "PASS: warning preference respected; visible tags preferred; localized reveal controls recognized; unknown preserved; rendered reveal link"
)

local Client = require("ao3lib.ao3.client")
local requests, reloads = {}, 0
Browser.browse_window = {
    reload = function()
        reloads = reloads + 1
    end,
}
Client.getHiddenTags = function(_, id, kind)
    requests[#requests + 1] = { id = id, kind = kind }
    return {
        success = true,
        tags = kind == "warnings" and { "Major Character Death" } or { "Slow Burn", "Friends to Lovers" },
    }
end
local View = require("ao3lib.ui.work_view")
rows = Browser:generateTable({}, { hidden_work }, function() end, function() end)
local actions
html, actions = View.html(hidden_work, rows)
assert(html:find("Show warnings", 1, true) and html:find("Show additional tags", 1, true))
assert(#actions == 4) -- title, author, and the two reveal links
assert(not html:find("Major Character Death", 1, true) and not html:find("Slow Burn", 1, true))
actions[3]()
assert(requests[1].kind == "warnings" and not hidden_work.warnings_hidden and hidden_work.tags_hidden and reloads == 1)
rows = Browser:generateTable({}, { hidden_work }, function() end, function() end)
html, actions = View.html(hidden_work, rows)
assert(html:find("Major Character Death", 1, true) and html:find("Show additional tags", 1, true))
actions[3]()
assert(requests[2].kind == "freeforms" and not hidden_work.tags_hidden and reloads == 2)
rows = Browser:generateTable({}, { hidden_work }, function() end, function() end)
html = View.html(hidden_work, rows)
assert(
    html:find("Slow Burn", 1, true)
        and html:find("Friends to Lovers", 1, true)
        and not html:find("Show additional tags", 1, true)
)
hidden_work.tags_hidden = true
Client.getHiddenTags = function()
    return { success = false, error = "Maintenance" }
end
rows = Browser:generateTable({}, { hidden_work }, function() end, function() end)
for _, row in ipairs(rows) do
    if row[1] == "     Other Tags:" then row.callback() end
end
assert(hidden_work.tags_hidden and reloads == 2)
print(
    "PASS: warnings and freeforms reveal independently; current page reloads; failed reveal keeps the control and hidden state"
)
