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
