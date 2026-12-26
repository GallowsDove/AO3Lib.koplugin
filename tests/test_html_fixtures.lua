-- Synthetic AO3 pages with fictional data. Keep the real KOReader selector
-- engine while using the client harness for offline HTTP and settings.
local koreader = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
package.path = koreader .. "/common/?.lua;../koreader/common/?.lua;" .. package.path
local htmlparser = require("htmlparser")
local H = dofile("tests/support/client.lua")
require("htmlparser").parse = htmlparser.parse

local Parser = require("ao3lib.ao3.parser")
local Work = require("ao3lib.ao3.work_parser")
local Series = require("ao3lib.ao3.series_parser")
local User = require("ao3lib.ao3.user_parser")
local Bookmark = require("ao3lib.ao3.bookmark_parser")
local Collection = require("ao3lib.ao3.collection_parser")

local function fixture(name)
    local file = assert(io.open("tests/fixtures/ao3/" .. name .. ".html", "rb"))
    local body = file:read("*a")
    file:close()
    return body
end

local function page(name)
    return Parser.parseHTML(fixture(name))
end

local listing = page("work_restricted")
assert(Parser.isLoggedOut(listing) and not Parser.requiresLogin(listing))
local works = Work.parseWorkSearchResults(listing)
assert(works.total == 1349 and #works == 2 and works[2].is_unavailable)
local first = works[1]
assert(first.id == 42 and first.is_restricted and first.title == "Wind & Water")
assert(first.warnings_hidden and #first.warnings == 0 and first.tag_names[1] == "Boats & Ships")
assert(first.chapters == "2/2" and first.fandoms[1] == "Original Work")
local count, pages, next_page = Parser.listingPagination(listing, 1, "Works")
assert(count == 1349 and pages == 68 and next_page == 2)

-- Compare the complete parsed results, including pagination and unavailable
-- slots, against the same response parsed without section selection.
local function same(a, b)
    if type(a) ~= "table" then return a == b end
    if type(b) ~= "table" then return false end
    for key, value in pairs(a) do
        if not same(value, b[key]) then return false end
    end
    for key in pairs(b) do
        if a[key] == nil then return false end
    end
    return true
end

local Listing = require("ao3lib.ao3.listing_html")
local body = fixture("work_restricted")
    :gsub(
        '<div id="main">',
        [[<script>var html = '<div id="main">';</script>
        <div class="page" id='main' role="main">
        <!-- <ol class="work index group"> -->
        <div class="filters"><h3>100 Works</h3><input type="text"></div>]]
    )
    :gsub('<ol class="work index group">', [[<ol id="results" class='index  work group'>]])
    :gsub('<dl class="stats">', [[<blockquote class="summary"><ol><li>Nested</li></ol></blockquote><dl class="stats">]])
local reduced = assert(Listing.extract(body))
assert(#reduced < #body and not reduced:find("filters"))
assert(not reduced:find("/users/login") and reduced:find("Nested"))
local expected = Work.parseTagWorks(Parser.parseHTML(body), 1)
assert(expected.total == 1349 and not expected.last_page)
assert(same(expected, Work.parseTagWorks(Parser.parseHTML(reduced), 1)))
H.enqueue(H.response(200, body))
assert(same(expected, H.client:searchByTag("Original", nil, 1).result_works))
H.enqueue(H.response(200, body))
assert(not H.client:searchByTag("Original", nil, 2).success)

-- Indexed lookups must preserve document order, restrict groups to children
-- of .tags, and distinguish an unrelated class from the requested element.
local rich = body:gsub(
    '<dl class="stats">',
    [[
    <ul class="tags"><li class="freeforms"><a>Second</a><a>Third</a></li>
    <li class="characters"><a>B</a><a>A</a></li>
    <li class="relationships"><a>B/A</a></li></ul>
    <div class="freeforms"><a>Unrelated</a></div>
    <ul class="series"><li>Part 2 of <a href="/series/21">First</a></li>
    <li>Part 1 of <a href="/series/11">Second</a></li></ul>
    <span class="words">Wrong</span><dl class="stats">]]
)
local rich_work = Work.parseWorkSearchResults(Listing.parse(assert(Listing.extract(rich))))[1]
assert(table.concat(rich_work.tag_names, "|") == "Boats & Ships|Second|Third")
assert(table.concat(rich_work.characters, ",") == "B,A" and rich_work.relationships[1] == "B/A")
assert(rich_work.words == "1,234" and rich_work.series[1].id == 21 and rich_work.series[2].id == 11)

-- Compare a full batch against the full DOM, including the unavailable
-- slot between works, distinct authors, repeated series and hidden warnings.
do
    local start, last = rich:find('<li class="work blurb group".-</dl>%s*</li>')
    local template = rich:sub(start, last):gsub(
        '<li class="freeforms"><a class="tag">',
        [[
        <li class="relationships"><a class="tag" href="/tags/A/works">A/B</a></li>
        <li class="relationships"><a class="tag" href="/tags/B/works">B/C</a></li>
        <li class="characters"><a class="tag" href="/tags/C/works">C</a></li>
        <li class="characters"><a class="tag" href="/tags/D/works">D</a></li>
        <li class="freeforms"><a class="tag" href="/tags/E/works">A &amp; B</a></li>
        <li class="freeforms"><a class="tag" href="/tags/F/works">F</a></li>
        <li class="freeforms"><a class="tag">]]
    )
    -- AO3 quotes list classes differently from anchor attributes and
    -- separates neighbouring tags with a space.
    local index = body:gsub(
        [[<ol id="results"]],
        [[<p><a href="/media">Browse</a>
        <h3 class="landmark heading">Works</h3>
        <ol id="results"]]
    )
    index = index:gsub(
        '<li class="freeforms"><a class="tag">Boats &amp; Ships</a></li>',
        [[<li class='freeforms'><a class="tag" href="/tags/Sea/works">Sea</a></li> <li class='freeforms'><a class="tag" href="/tags/Ships/works">Ships</a></li>]]
    )
    local selected, _, compacted = Listing.extract(index, "works")
    assert(selected and compacted == 2)
    H.enqueue(H.response(200, index))
    assert(same(Work.parseTagWorks(Parser.parseHTML(index), 1), H.client:searchByTag("Original", nil, 1).result_works))

    local unusual = template:gsub(">F</a>", "><em>F</em></a>"):gsub(">D</a>", ">D\nE</a>")
    local mixed = rich:sub(1, start - 1) .. unusual .. rich:sub(last + 1)
    local _, _, mixed_count = Listing.extract(mixed, "works")
    assert(mixed_count == 2)
    H.enqueue(H.response(200, mixed))
    assert(same(Work.parseTagWorks(Parser.parseHTML(mixed), 1), H.client:searchByTag("Original", nil, 1).result_works))

    local rows = {}
    for i = 1, 19 do
        rows[i] = template:gsub("42", tostring(100 + i)):gsub("Writer", "Writer" .. i)
    end
    local batch = rich:sub(1, start - 1)
        .. table.concat(rows, "", 1, 9)
        .. rich:sub(last + 1):gsub("</ol>", function()
            return table.concat(rows, "", 10) .. "</ol>"
        end, 1)
    local reduced_batch, _, count = Listing.extract(batch, "works")
    assert(count == 19 * 6 and #reduced_batch < #batch)
    local result = Work.parseTagWorks(Parser.parseHTML(batch), 1)
    assert(result[10].is_unavailable and result[11].id == 110 and result[20].id == 119)
    H.enqueue(H.response(200, batch))
    assert(same(result, H.client:searchByTag("Original", nil, 1).result_works))

    local hidden = batch:gsub('class="tag">Boats', 'href="/tags/show_hidden?work_id=1">Boats')
    H.enqueue(H.response(200, hidden))
    local actual = H.client:searchByTag("Original", nil, 1).result_works
    assert(actual[1].tags_hidden and #actual[1].tag_names == 0)
    assert(same(Work.parseTagWorks(Parser.parseHTML(hidden), 1), actual))
end

-- The scan must check the opening tag of a retained section as well as
-- nested and void elements. Quoted '>' requires KOReader's escaping pass.
do
    local function scan(markup)
        local selected, _, _, checked = Listing.extract(markup, "works")
        assert(selected)
        local root, fast = Listing.parse(selected, checked)
        return root, fast, checked
    end

    local _, fast, checked = scan(body:gsub('alt="Restricted"', [[alt='a=b "quoted"']]))
    assert(checked and fast)
    for _, tag in ipairs({ "h3", "a", "img" }) do
        for _, quote in ipairs({ "'", '"' }) do
            local markup = body:gsub("<" .. tag .. " ", "<" .. tag .. " data-test=" .. quote .. "a > b" .. quote .. " ")
            local root, quick, safe = scan(markup)
            assert(not safe and not quick and root:select(tag)[1].attributes["data-test"] == "a > b")
        end
    end
    assert(not Listing.extract(body:gsub('alt="Restricted"', 'alt="a < b"'), "works"))
end

local original_opts = htmlparser_opts
local html, fast = Listing.parse([[<a title="a > b">text</a>]])
assert(not fast and html:select("a")[1].attributes.title == "a > b")
htmlparser_opts = { keep_comments = true }
local _, custom_fast = Listing.parse(reduced, true)
assert(not custom_fast and htmlparser_opts.keep_comments)
htmlparser_opts = original_opts
local parser = require("htmlparser")
local original_parse = parser.parse
parser.parse = function()
    assert(htmlparser_opts.keep_danger_placeholders)
    error("simulated parser failure")
end
local ok, failure = pcall(Listing.parse, reduced)
parser.parse = original_parse
assert(not ok and failure:find("simulated parser failure") and htmlparser_opts == original_opts)

local series_body = body:gsub('<h3 class="heading">', function()
    return fixture("series"):match('<div id="main">(.-)</div>') .. '<h3 class="heading">'
end)
series_body = series_body
    :gsub('<ol id="results"[^>]*>', '<ul class="series work index group">')
    :gsub("</ol>(%s*</div>%s*</body>)", "</ul>%1")
local series_main = assert(Listing.extract(series_body, "series"))
assert(series_main:find("series meta group") and not series_main:find("/users/login"))
H.enqueue(H.response(200, series_body))
local series_works = H.client:getWorksFromSeries(7, 1).works
assert(same(series_works.series_info, Series.parseSeriesDetails(Parser.parseHTML(series_body), 7)))
assert(series_works[1].id == 42 and series_works[2].is_unavailable)

assert(not Listing.extract(fixture("bookmarks")))
assert(not Listing.extract((body:gsub("index  work", "other"))))
assert(not Listing.extract((body:gsub("</ol>", "", 1))))
assert(not Listing.extract((body:gsub("</body>", ""):gsub("</div>%s*</html>", ""))))
assert(not Listing.extract((body:gsub("</ol>", '</ol><ol class="work index group"></ol>', 1))))
local unknown = body:gsub("index  work", "other")
H.enqueue(H.response(200, unknown))
assert(same(expected, H.client:searchByTag("Original", nil, 1).result_works))

H.enqueue(H.response(200, fixture("work")))
local work = assert(H.client:getWorkMetadata("42").work_metadata)
assert(work.title == first.title and work.author == "Ink" and work.author_accounts[1] == "Writer")
assert(work.summary == "The first tide.\n\nThe next\nmorning.")
assert(work.series[1].position == "2" and work.series[1].title == "Sea & Sky")
assert(work.markedForLater and work.subscriptionID == "912")
assert(work.rating == "General Audiences" and work.warnings[1] == "No Archive Warnings Apply")
assert(work.wordcount == "1234" and work.bookmarks == "23" and work.iswip == "Complete")
assert(work.epub_link == "https://archiveofourown.org/downloads/42/Tides.epub")
assert(work.chapterData[1].id == "101" and work.chapterData[2].name == "2. Dusk")
local multi = Work.parseWorkPage(page("work_multi_author"))
assert(multi.author == "Ink, Pen" and multi.author_accounts[2] == "Coauthor" and multi.gifted_to == "Reader")
assert(multi.chapterData[1].id == "202" and multi.chapterData[2].id == "201")
assert(not multi.epub_link and #multi.series == 0)
assert(multi.subscriptionID == nil and multi.markedForLater == nil and multi.bookmarkID == nil)
do
    local source = fixture("work")
        :gsub("Mark as Read", "Mark for Later")
        :gsub("edit_subscription_912", "new_subscription")
        :gsub("</body>", '<div id="bookmark-form"><form action="/works/42/bookmarks"></form></div></body>')
    local absent = Work.parseWorkPage(Parser.parseHTML(source))
    assert(absent.markedForLater == false and absent.subscriptionID == false and absent.bookmarkID == false)
    local changed = source
        :gsub("Mark for Later", "Unknown")
        :gsub("new_subscription", "unknown")
        :gsub("/works/42/bookmarks", "/unknown")
    local unknown = Work.parseWorkPage(Parser.parseHTML(changed))
    assert(unknown.markedForLater == nil and unknown.subscriptionID == nil and unknown.bookmarkID == nil)
    for href, expected_id in pairs({ ["/bookmarks/45/edit"] = "45", ["/works/42/bookmarks/new"] = false }) do
        local linked = fixture("work"):gsub(
            '<div id="main">',
            '<div id="main"><a class="bookmark_form_trigger_for_42" href="' .. href .. '">Bookmark</a>'
        )
        H.enqueue(H.response(200, linked))
        local metadata = H.client:getWorkMetadata("42").work_metadata
        assert(metadata.bookmarkID == expected_id and metadata.bookmarkContent == nil)
    end
    local later = Work.parseAccountHistory(listing, true)
    assert(later[1].markedForLater == true and later[2].markedForLater == nil)
    assert(Work.parseAccountHistory(listing, false)[1].markedForLater == nil)
end

local series = Series.parseSeriesDetails(page("series"), 7)
assert(series.title == "Sea & Sky" and series.summary == "A long voyage.")
assert(series.authors[1].username == "Writer" and series.authors[2].username == "Pen")
assert(series.work_count == "2" and series.complete == "Yes" and series.bookmarks == "23")
local series_page = fixture("user_series"):gsub("<body>", "<body><div>Navigation</div>")
local series_list = assert(Listing.extract(series_page, "series_list"))
assert(not series_list:find("Navigation"))
assert(
    same(
        Series.parseUserSeriesPage(Parser.parseHTML(series_page)),
        Series.parseUserSeriesPage(Listing.parse(series_list))
    )
)
H.enqueue(H.response(200, series_page))
local result = H.client:getUserSeries("Writer", "Ink", 1)
assert(result.success and result.next_page == 2 and result.total_items == 23)
assert(#result.series == 1 and result.series[1].id == 7 and result.series[1].title == series.title)
assert(result.series[1].word_count == 12345 and result.series[1].author_username == "Writer")

local outside = series_page
    :gsub('<ol class="pagination">.-</ol>', "")
    :gsub("</body>", '<a rel="next" href="?page=3">Next</a></body>')
local trimmed, reason = Listing.extract(outside, "series_list")
assert(not trimmed and reason == "external_pagination")
H.enqueue(H.response(200, outside))
assert(H.client:getUserSeries("Writer", "Ink", 2).next_page == 3)

local profile = page("user_profile")
assert(User.parseSession(profile).username == "Writer")
local user = User.parseUserPage(profile)
assert(
    user.username == "Writer" and user.total_works == 1027 and user.total_bookmarks == 1015 and user.total_series == 2
)
assert(user.total_pseuds == 3 and user.total_collections == 7 and user.total_gifts == 4)
assert(user.fandoms[1].name == "Sea & Sky" and user.fandoms[1].id == "83" and user.fandoms[1].count == 1012)

local profile_body = fixture("user_profile"):gsub('<div id="main">', '<div id="main"><div>Recent works</div>')
local compact = assert(Listing.extract(profile_body, "profile"))
assert(not compact:find("Recent works") and not compact:find("My Bookmarks"))
assert(same(user, User.parseUserPage(Listing.parse(compact))))
do
    local form = [[<form action="/users/Reader/subscriptions/42">
        <input name="subscription[subscribable_type]" value="User">
        <input name="subscription[subscribable_id]" value="7"></form>]]
    local with_user = profile_body:gsub('<div id="main">', form .. '<div id="main">')
    local selected = assert(Listing.extract(with_user, "profile"))
    assert(User.parseUserPage(Listing.parse(selected)).subscriptionID == "42")
    local subscribe = form:gsub("User", "Series"):gsub("/42", "")
    local with_series = series_body:gsub('<h3 class="heading">', subscribe .. '<h3 class="heading">', 1)
    selected = assert(Listing.extract(with_series, "series"))
    assert(Series.parseSeriesDetails(Listing.parse(selected), 7).subscriptionID == false)
end
H.enqueue(H.response(200, profile_body))
assert(same(user, H.client:getUserData("Writer", "Writer").user_data))
local unusual = profile_body:gsub('id="dashboard"', 'id="unrecognized"')
assert(Listing.extract(unusual, "profile"))
local relocated = unusual
    :gsub('<div id="unrecognized">(.-)</div>', "")
    :gsub("</body>", function()
        return "<nav>" .. unusual:match('<div id="unrecognized">(.-)</div>') .. "</nav></body>"
    end)
    :gsub("Works %(1,027%)", "Works (<b>1,027</b>)")
local selected = assert(Listing.extract(relocated, "profile"))
assert(same(user, User.parseUserPage(Listing.parse(selected))))
local missing = profile_body:gsub('<div id="dashboard">.-</div>', "")
local fragment, reason = Listing.extract(missing, "profile")
assert(not fragment and reason == "missing_counts")
H.enqueue(H.response(200, missing))
assert(same(User.parseUserPage(Parser.parseHTML(missing)), H.client:getUserData("Writer", "Writer").user_data))
H.enqueue(H.response(200, unusual))
assert(same(user, H.client:getUserData("Writer", "Writer").user_data))

local bookmarks = Bookmark.parseUserBookmarks(page("bookmarks"))
assert(bookmarks.total == 2 and bookmarks[1].id == 42 and bookmarks[2].is_unavailable)
local saved = bookmarks[1].bookmark
assert(saved.bookmarker == "Reader" and saved.status == "rec" and saved.notes == "Read again & again.")
assert(saved.tags[1] == "For later" and saved.collections[1] == "Harbor")
local deleted_page = Bookmark.parseUserBookmarks(page("work_deleted"))
assert(deleted_page.total == 1)
local deleted = deleted_page[1]
assert(deleted.is_deleted and deleted.bookmark.status == "private" and deleted.bookmark.notes == "Keep this note.")
local form, id = Bookmark.parseSeriesBookmark(page("bookmark_form"), 7)
assert(id == "45" and form.private and not form.rec and form.notes == "Salt & sand")
assert(form.tags == "Sea, Sky" and form.collections == "harbor, pier")

local collection = Collection.parseUserCollectionsPage(page("collections"))[1]
assert(collection.id == "harbor" and collection.title == "Harbor & Pier")
assert(collection.authors[1].username == "Writer" and collection.authors[2].username == "Reader")
assert(
    collection.work_count == 1204 and collection.bookmark_count == 8 and collection.summary == "A shared collection."
)

-- Session identity, favorite tags and muted users must still come from the
-- same account after trimming navigation and footer content.
local function accountPage(username, content)
    return [[<html><body class="home logged-in">
        <div id="header"><script>var link = '<a href="/users/Fake">';</script>
        <a href="/users/Other/works">Works</a><a href="/users/]] .. username .. [[">Me</a>
        <ul><li>Navigation</li></ul></div><div id="main">]] .. content .. [[</div>
        <div id="footer">Footer</div></body></html>]]
end
local home = accountPage("Writer", [[<div class="favorite module"><a href="/tags/Ink/works">Ink</a></div>]])
local function mutePage(username, content)
    return accountPage(username, '<form action="/users/' .. username .. '/muted/users/confirm_mute"></form>' .. content)
end
local muted = mutePage(
    "Writer",
    [[<ul><li class="user pseud blurb">
    <a href="/users/Reader/pseuds/R">R</a><a href="/users/Writer/muted/users/12/confirm_unmute">Undo</a>
    </li></ul><ol class="pagination"><li><a rel="next" href="?page=2">Next</a></li></ol>]]
)
for mode, original in pairs({ session = home, mutes = muted }) do
    local trimmed = assert(Listing.extract(original, mode))
    assert(not trimmed:find("Navigation") and not trimmed:find("Footer"))
    assert(not Listing.extract(fixture("login"), mode))
end
local before = #H.calls
H.enqueue(H.response(200, home), H.response(200, muted), H.response(200, mutePage("Writer", "")))
local highlights = H.client:getAccountHighlights()
assert(highlights.success and highlights.favorites.tags[1].name == "Ink")
assert(highlights.mutes.username == "Writer" and highlights.mutes.users[1].name == "Reader")
assert(#H.calls == before + 3 and H.calls[#H.calls].url:find("/users/Writer/muted/users?page=2", 1, true))
do
    local cache = require("ao3lib.ao3.mute_cache")
    cache.remember(highlights.mutes)
    local list = assert(cache.snapshot())
    assert(list.users[1].id == "12")
    local confirm = accountPage(
        "Writer",
        [[<form action="/users/Writer/muted/users/12">
        <input name="_method" value="delete"><input name="authenticity_token" value="signed">
        </form>]]
    )
    local start = #H.calls
    H.enqueue(
        H.response(200, confirm),
        H.response(302, "", { location = "/users/Writer/muted/users" }),
        H.response(200, mutePage("Writer", ""))
    )
    local updated = H.client:setMutedUser("Reader", false, list)
    assert(updated.success and #updated.users == 0 and #H.calls == start + 3)
    assert(H.calls[start + 1].url:match("/12/confirm_unmute$") and H.calls[start + 2].method == "POST")
    assert(H.calls[start + 2].body:find("authenticity_token=signed", 1, true))
    start = #H.calls
    H.enqueue(H.response(200, confirm), H.response(200, mutePage("Writer", "")))
    assert(H.client:setMutedUser("Reader", false, list).success and #H.calls == start + 2)
    H.enqueue(H.response(200, (confirm:gsub('/users/Writer">Me', '/users/Other">Me'))))
    assert(not H.client:setMutedUser("Reader", false, list).success and #H.calls == start + 3)
    cache.invalidate()
end
local other_home = accountPage("Other", '<div class="browse module"></div>')
H.enqueue(H.response(200, other_home), H.response(200, mutePage("Other", "")))
local other = H.client:getAccountHighlights()
assert(other.mutes.username == "Other" and #other.mutes.users == 0 and #other.favorites.tags == 0)
H.enqueue(H.response(200, other_home), H.response(200, muted))
assert(not H.client:getAccountHighlights().mutes.success)
H.enqueue(H.response(200, fixture("login")))
assert(not H.client:getAccountHighlights().success and #H.queue == 0)

do
    local contents = fixture("bookmarks")
        :match('<div id="main">(.-)</div></body>')
        :gsub('<li class="bookmark blurb group">', '<li id="bookmark_17" class="bookmark blurb group">', 1)
        :gsub('href="/users/Reader"', 'href="/users/Reader/pseuds/R"')
    H.enqueue(H.response(200, accountPage("Reader", contents)), H.response(200, accountPage("Writer", contents)))
    assert(H.client:getWorksFromUserPage("Reader", "R", "bookmarks").works[1].bookmarkID == "17")
    assert(H.client:getWorksFromUserPage("Reader", "R", "bookmarks").works[1].bookmarkID == nil)
    -- Retain notes, unavailable entries, subscription forms and navigation.
    for _, name in ipairs({ "bookmarks", "work_deleted" }) do
        local source = fixture(name):gsub('<div id="main">', '<div id="main"><form>Filter controls</form>')
        local trimmed = assert(Listing.extract(source, "bookmarks"))
        assert(not trimmed:find("Filter controls"))
        local expected = Bookmark.parseUserBookmarks(Parser.parseHTML(source))
        H.enqueue(H.response(200, source), H.response(200, source))
        assert(same(expected, H.client:getWorksFromUserPage("Reader", "Reader", "bookmarks").works))
        assert(same(expected, H.client:getBookmarksFromCollection("harbor").works))
    end
    local short = [[<html><body><div>Navigation</div><div id="main"><ol>
    <li class="user short blurb"><h5 class="byline"><a href="/users/Reader/pseuds/R">R</a></h5>
    <blockquote class="notes">Keep me</blockquote></li></ol><a rel="next" href="?page=2">Next</a></div></body></html>]]
    assert(not assert(Listing.extract(short, "bookmark_entries")):find("Navigation"))
    H.enqueue(H.response(200, short), H.response(200, short))
    local entries = H.client:getWorkBookmarks(42)
    assert(entries.bookmarks[1].notes == "Keep me" and entries.next_page == 2)
    assert(same(entries, H.client:getSeriesBookmarks(7)))
    local collections = fixture("collections"):gsub("<body>", "<body><div>Navigation</div>"):gsub(
        "</div></body>",
        '<div class="pagination"><a class="next" href="?page=2">Next</a></div></div></body>'
    )
    assert(not assert(Listing.extract(collections, "collections")):find("Navigation"))
    H.enqueue(H.response(200, collections))
    local list = H.client:getUserCollections("Writer", 1)
    assert(list.next_page == 2 and same(list.collections[1], collection))
    local subscriptions = [[<html><body class="logged-in"><div>Navigation</div><div id="main">
    <dl class="subscription"><dt><a href="/works/42">Title</a></dt>
    <dd><form action="/users/Writer/subscriptions/88"></form></dd>
    <dt>Deleted</dt><dd><form action="/users/Writer/subscriptions/89"></form></dd></dl>
    <a rel="next" href="?page=2">Next</a></div></body></html>]]
    assert(not assert(Listing.extract(subscriptions, "subscriptions")):find("Navigation"))
    local session = require("ao3lib.ao3.session")
    session.invalidateStatus()
    H.enqueue(H.response(200, home), H.response(200, subscriptions), H.response(200, fixture("login")))
    local subs = H.client:getSubscriptions()
    assert(subs.next_page == 2 and subs.subscriptions[1].target == "42")
    assert(subs.subscriptions[2].subscription_id == "89" and subs.subscriptions[2].kind == "Unavailable")
    assert(H.client:getWorksFromAccountHistory(false, 1).auth_required)
    assert(not session.cachedStatus() and #H.queue == 0)
end
-- Exercise the client entry points, not just the section scanner. Validate
-- the DOM input and compare every returned field against full-page parsing.
do
    local Comments = require("ao3lib.ao3.comments")
    local function pageWith(content, dashboard)
        return [[<html><body><div id="header">Navigation</div>]]
            .. (dashboard or "")
            .. '<div id="main">'
            .. content
            .. '</div><div id="footer">Footer</div></body></html>'
    end
    local function check(mode, source, full, request)
        local expected = full(Parser.parseHTML(source))
        local fragment = assert(Listing.extract(source, mode))
        assert(not fragment:find("Navigation") and not fragment:find("Footer"))
        local received
        local engine = require("htmlparser")
        local parse = engine.parse
        engine.parse = function(input)
            received = input
            return parse(input)
        end
        H.enqueue(H.response(200, source))
        local actual = request()
        engine.parse = parse
        assert(received == fragment, mode)
        assert(same(expected, actual), mode)
        return actual, fragment
    end

    local thread = [[<ol class="thread"><li class="comment" id="comment_21">
        <h4 class="byline"><a href="/users/Reader/pseuds/R">R</a></h4>
        <blockquote class="userstuff"><p>First</p></blockquote>
        <a id="add_comment_reply_link_21">Reply</a>
        <ol class="thread"><li class="comment" id="comment_22">
        <h4 class="byline">Guest</h4><blockquote class="userstuff">Reply</blockquote></li></ol></li></ol>
        <ol class="pagination"><li><a rel="next" href="?page=2">Next</a></li></ol>]]
    local comments = '<div id="comments_placeholder">' .. thread .. "</div>"
    local article = [[<div class="userstuff module" role="article"><div><p>Story text</p></div></div>]]
    local bookmark =
        [[<div id="bookmark-form"><form action="/bookmarks/71"><textarea id="bookmark_notes">My note</textarea></form></div>]]
    local source = fixture("work")
        :gsub('<div id="chapters">', '<div id="chapters">' .. article)
        :gsub("</div>%s*</body>", comments .. bookmark .. "</div></body>")
    local metadata, reduced = check("work_metadata", source, function(root)
        local result = Work.parseWorkPage(root)
        result.id = "42"
        return result
    end, function()
        return H.client:getWorkMetadata("42").work_metadata
    end)
    assert(not reduced:find("Story text") and not reduced:find("comment_21"))
    assert(metadata.bookmarkID == "71" and metadata.bookmarkContent.notes == "My note" and #metadata.chapterData == 2)
    local outside = fixture("work"):gsub("</body>", bookmark .. "</body>")
    local fragment, reason = Listing.extract(outside, "work_metadata")
    assert(not fragment and reason == "external_work_controls")
    H.enqueue(H.response(200, outside))
    assert(H.client:getWorkMetadata("42").work_metadata.bookmarkID == "71")
    local result, scope = check("comments", source, function(root)
        return Comments.list(root, Parser.parseFromHTML, 1)
    end, function()
        return H.client:getComments(42, 101, 1)
    end)
    assert(not scope:find("Story text") and result.comments[2].depth == 1 and result.comments[1].can_reply)
    assert(result.next_page == 2)
    check("comment_thread", pageWith(thread), function(root)
        return Comments.list(root, Parser.parseFromHTML, 1, 21)
    end, function()
        return H.client:getComments(42, nil, 1, 21)
    end)
    local empty = pageWith('<div id="comments_placeholder"></div>')
    H.enqueue(H.response(200, empty))
    assert(#H.client:getComments(42).comments == 0)
    assert(not Listing.extract(fixture("login"), "comments"))
    assert(not Listing.extract(fixture("login"), "comment_thread"))
    H.enqueue(H.response(200, fixture("login")))
    assert(H.client:getComments(42).auth_required)
    assert(not Listing.extract(source:gsub("</div>%s*</body>", "</body>"), "work_metadata"))

    local people = pageWith([[<ol><li class="user pseud"><h4 class="heading"><a>Ink</a><a>Writer</a></h4>
        <h5 class="heading"><a href="/users/Writer/works">12 works</a>
        <a href="/users/Writer/bookmarks">5 bookmarks</a><a href="?recs_only=true">2 recs</a></h5></li></ol>]])
    local users = check("user_search", people, User.parseUserSearchResults, function()
        return H.client:searchForUsers("Writer").result_users
    end)
    assert(users[1].username == "Writer" and users[1].bookmarks_count == 5)
    local pseuds = check("pseuds", people, User.parseUserPseuds, function()
        return H.client:getUserPseuds("Writer").pseuds
    end)
    assert(pseuds[1].name == "Ink" and pseuds[1].recs_count == 2)
    local tags = check(
        "tag_search",
        pageWith([[<ul><li><span><a class="tag">Sea &amp; Sky</a> (13)</span></li></ul>]]),
        Parser.parseTagSearchResults,
        function()
            return H.client:searchForTags("Sea").result_tags
        end
    )
    assert(tags[1].uses == 13)
    local collection = pageWith(
        [[<div class="primary header module"><h2 class="heading">Harbor</h2>
        <blockquote class="userstuff"><p>Description</p></blockquote></div><div>Recent works</div>]],
        [[<div id="dashboard"><a href="/collections/harbor/works">Works (1,200)</a>
        <a href="/collections/harbor/bookmarks">Bookmarks (15)</a></div>]]
    )
    local info, sections = check("collection", collection, function(root)
        return Collection.parseCollection(root, "harbor")
    end, function()
        return H.client:getCollectionInfo("harbor").collection
    end)
    assert(info.work_count == 1200 and info.bookmark_count == 15 and not sections:find("Recent works"))
end

local login = page("login")
assert(Parser.requiresLogin(login) and User.parseSession(login).logged_in == false)
H.enqueue(H.response(200, fixture("user_profile")), H.response(200, "TOKEN"), H.response(200, fixture("login")))
local expired = H.client:markForLaterWork("42", false)
assert(not expired.success and expired.auth_required and H.calls[#H.calls].method == "POST")
H.enqueue(H.response(200, fixture("maintenance")))
local outage = H.client:getWorkMetadata("42")
assert(not outage.success and outage.retry_later and not outage.auth_required)
print("PASS: AO3 page fixtures parsed with KOReader's HTML parser")
