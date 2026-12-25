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
assert(not multi.epub_link and not multi.subscriptionID and #multi.series == 0)

local series = Series.parseSeriesDetails(page("series"), 7)
assert(series.title == "Sea & Sky" and series.summary == "A long voyage.")
assert(series.authors[1].username == "Writer" and series.authors[2].username == "Pen")
assert(series.work_count == "2" and series.complete == "Yes" and series.bookmarks == "23")
H.enqueue(H.response(200, fixture("user_series")))
local result = H.client:getUserSeries("Writer", "Ink", 1)
assert(result.success and result.next_page == 2 and result.total_items == 23)
assert(#result.series == 1 and result.series[1].id == 7 and result.series[1].title == series.title)
assert(result.series[1].word_count == 12345 and result.series[1].author_username == "Writer")

local profile = page("user_profile")
assert(User.parseSession(profile).username == "Writer")
local user = User.parseUserPage(profile)
assert(
    user.username == "Writer" and user.total_works == 1027 and user.total_bookmarks == 1015 and user.total_series == 2
)
assert(user.total_pseuds == 3 and user.total_collections == 7 and user.total_gifts == 4)
assert(user.fandoms[1].name == "Sea & Sky" and user.fandoms[1].id == "83" and user.fandoms[1].count == 1012)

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

local login = page("login")
assert(Parser.requiresLogin(login) and User.parseSession(login).logged_in == false)
H.enqueue(H.response(200, fixture("user_profile")), H.response(200, "TOKEN"), H.response(200, fixture("login")))
local expired = H.client:markForLaterWork("42", false)
assert(not expired.success and expired.auth_required and H.calls[#H.calls].method == "POST")
H.enqueue(H.response(200, fixture("maintenance")))
local outage = H.client:getWorkMetadata("42")
assert(not outage.success and outage.retry_later and not outage.auth_required)
print("PASS: AO3 page fixtures parsed with KOReader's HTML parser")
