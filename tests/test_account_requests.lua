-- Count actual HTTP calls through the client, using KOReader's HTML parser.
local koreader = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
package.path = koreader .. "/common/?.lua;../koreader/common/?.lua;" .. package.path
local htmlparser = require("htmlparser")
local H = dofile("tests/support/client.lua")
package.loaded.htmlparser = htmlparser
local client = H.client
local function page(content, username)
    return H.response(
        200,
        '<body class="logged-in"><nav><a href="/users/'
            .. (username or "Writer")
            .. '">Me</a></nav><div id="main">'
            .. content
            .. "</div></body>"
    )
end
local token = '<input name="authenticity_token" value="embedded">'
local function bookmark(path)
    return page(
        '<div id="bookmark-form"><form action="'
            .. path
            .. '">'
            .. token
            .. '<select name="bookmark[pseud_id]"><option selected="selected" value="17">Writer</option></select></form></div>'
    )
end
local saved = H.response(302, "", { location = "/bookmarks/45" })
H.enqueue(
    page('<a class="bookmark_form_trigger_for_34" href="/works/34/bookmarks/new">Add</a>'),
    bookmark("/works/34/bookmarks"),
    saved
)
local work = client:getUsersWorkBookmark(34)
assert(work.success and not work.bookmark_data.token)
assert(client:updateBookmark(34, nil, "Notes", nil, nil, false, false, "work", work.form_state).success)
assert(#H.calls == 3 and H.calls[3].body:find("authenticity_token=embedded", 1, true))
assert(H.calls[3].body:find("bookmark%5Bpseud_id%5D=17", 1, true))
H.enqueue(bookmark("/bookmarks/45"), saved)
local series = client:getUsersSeriesBookmark(12)
assert(client:updateBookmark(12, "45", "", nil, nil, false, false, "series", series.form_state).success)
assert(#H.calls == 5)
-- Edit tokens cannot authorize deletion.
H.enqueue(H.response(200, "TOKEN"), saved)
assert(client:deleteBookmark("45", series.form_state).success)
assert(#H.calls == 7 and H.calls[7].body:find("authenticity_token=csrf", 1, true))
require("ao3lib.ao3.session").invalidateStatus()
H.enqueue(page("", "Other"))
assert(not client:deleteBookmark("45", series.form_state).success)
assert(#H.calls == 8 and H.calls[8].method == "GET" and #H.queue == 0)

local json = require("dkjson")
local decode = json.decode
json.decode = function(value)
    if value == "CREATED" then return { item_id = 55 } end
    if value == "REMOVED" then return { item_success_message = "Removed" } end
    return decode(value)
end
local before = #H.calls
H.enqueue(
    page(
        '<form action="/users/Writer/favorite_tags">'
            .. token
            .. '<input name="favorite_tag[tag_id]" value="11"></form>'
    ),
    H.response(201, "CREATED")
)
local favorite = client:getFavoriteTagState("Ink")
assert(client:setFavoriteTag("Ink", true, favorite).success and #H.calls == before + 2)
assert(H.calls[#H.calls].headers["X-CSRF-Token"] == "embedded")
local subscription = '<form action="/users/Writer/subscriptions/55">'
    .. token
    .. '<input name="subscription[subscribable_type]" value="Work"><input name="subscription[subscribable_id]" value="34"></form>'
H.enqueue(page(subscription), H.response(200, "REMOVED"))
local target = client:getSubscriptionTarget("Work", "34")
assert(client:setWorkSubscription("34", target.subscription_id, target.username, target.form_state).success)
assert(#H.calls == before + 4 and H.calls[#H.calls].headers["X-CSRF-Token"] == "embedded")
H.enqueue(page(subscription, "Other"))
assert(not client:getSubscriptionTarget("Work", "34").success and #H.queue == 0)

local comment = '<form id="comment_for_34" action="/works/34/comments">'
    .. token
    .. '<input name="comment[pseud_id]" value="17"></form>'
before = #H.calls
H.enqueue(page(comment), H.response(302, "", { location = "/comments/101" }))
assert(client:commentOnWork("Thanks!", 34).comment_id == "101" and #H.calls == before + 2)
assert(H.calls[before + 1].url:match("/comments/new$") and H.calls[before + 2].method == "POST")
H.enqueue(H.response(200, '<body class="logged-out"><div id="main">' .. comment .. "</div></body>"))
assert(client:commentOnWork("Thanks!", 34).auth_required and #H.calls == before + 3)
H.enqueue(page(comment), H.response(503, "Offline"))
assert(client:commentOnWork("Thanks!", 34).submission_uncertain and #H.calls == before + 5)

-- A warm login saves only the homepage request. Every write gets its own token.
local Session = require("ao3lib.ao3.session")
Session.invalidateStatus()
before = #H.calls
H.enqueue(page(""), H.response(200, "TOKEN"), H.response(201))
assert(client:kudosWork(34).success and #H.calls == before + 3)
H.enqueue(H.response(200, "TOKEN"), H.response(201))
assert(client:kudosWork(35).success and #H.calls == before + 5)
for _, read in ipairs({ false, true }) do
    H.enqueue(H.response(200, "TOKEN"), H.response(302, "", { location = "/works/34" }))
    assert(client:markForLaterWork(34, read).success)
    assert(H.calls[#H.calls - 1].url:match("/token_dispenser.json$"))
end
assert(#H.calls == before + 9)
Session:setCookies({ ["set-cookie"] = "session=changed; Path=/" }, "https://archiveofourown.org")
H.enqueue(H.response(200, '<body class="logged-out"><div id="main"></div></body>'))
assert(client:kudosWork(36).auth_required and #H.calls == before + 10 and #H.queue == 0)

-- Real selectors must see the same controls without unrelated page content.
local Listing = require("ao3lib.ao3.listing_html")
for mode, control in pairs({
    bookmark_link = '<a class="bookmark_form_trigger_for_34" href="/bookmarks/45/edit">Edit</a>',
    bookmark_form = '<div id="bookmark-form"><form><textarea>Notes &amp; tags</textarea></form></div>',
    subscription_form = subscription,
    favorite_form = '<form action="/users/Writer/favorite_tags">' .. token .. "</form>",
    comment_form = comment,
    mute_form = '<form action="/users/Writer/muted/users/12">' .. token .. "</form>",
    pseud_form = '<form class="edit_pseud" id="edit_pseud_17"></form>',
}) do
    local source = page("<script>" .. control .. "</script><p>Unrelated</p>" .. control).body
    local reduced = assert(Listing.extract(source, mode))
    assert(reduced == '<div id="main">' .. control .. "</div>", mode)
    assert(not Listing.extract(page("<p>No controls</p>").body, mode))
    assert(not Listing.extract('<div id="main">' .. control:gsub("</%w+>$", ""), mode), mode)
end
H.enqueue(page('<form class="edit_pseud" id="edit_pseud_17"></form>'))
assert(client:getAccountPseudID("Writer").pseud_id == "17")
