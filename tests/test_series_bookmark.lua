dofile("tests/support/client.lua")
local Client = require("ao3lib.ao3.client")
local parser = require("htmlparser")
local request
local form_action = "/series/12/bookmarks"
local form = {
    attributes = { action = form_action },
    select = function(_, selector)
        if selector == "textarea#bookmark_notes" then
            return {
                {
                    getcontent = function()
                        return "Notes &amp; tags"
                    end,
                },
            }
        end
        if selector == "input#bookmark_tag_string" then return { { attributes = { value = " One, ,Two " } } } end
        if selector == "input#bookmark_collection_names" then return { { attributes = { value = "A,B" } } } end
        if selector == "input#bookmark_private" then return { { attributes = { checked = "checked" } } } end
        return {}
    end,
}
parser.parse = function()
    form.attributes.action = form_action
    return {
        select = function(_, selector)
            if selector == "a.bookmark_form_trigger_for_34" then
                return { { attributes = { href = "/bookmarks/56/edit" } } }
            end
            if selector == "#bookmark-form > form" then return { form } end
            return {}
        end,
    }
end
require("ssl.https").request = function(req)
    request = { url = req.url, body = req.source and req.source() }
    if req.method == "POST" then return 1, 302, { location = "/bookmarks/45" } end
    req.sink("ok")
    return 1, 200, {}
end
Client.getSessionStatus = function()
    return { success = true, logged_in = true, username = "Reader" }
end
Client.requestAO3Token = function()
    return { success = true, token = "csrf" }
end
Client.getAccountPseudID = function()
    return { success = true, pseud_id = "7" }
end
local work = Client:getUsersWorkBookmark(34)
assert(work.success and work.bookmark_id == "56" and request.url:match("/bookmarks/56/edit$"))
assert(work.bookmark_data.notes == "Notes & tags" and work.bookmark_data.tags == "One, Two")
assert(work.bookmark_data.collections == "A, B" and work.bookmark_data.private and not work.bookmark_data.rec)
assert(not Client:getUsersWorkBookmark(35).success)
local result = Client:getUsersSeriesBookmark(12)
assert(result.success and not result.bookmark_id)
assert(request.url:match("/series/12$"))
form_action = "/bookmarks/45"
result = Client:getUsersSeriesBookmark(12)
assert(result.success and result.bookmark_id == "45")
form_action = "/series/999/bookmarks"
assert(not Client:getUsersSeriesBookmark(12).success)
assert(not Client:getUsersSeriesBookmark("../bad").success)
result = Client:updateBookmark(12, nil, "A note", "Tag", "Collection", true, false, "series")
assert(result.success and request.url:match("/series/12/bookmarks$") and request.body:find("bookmark%%5Bprivate%%5D=1"))
result = Client:updateBookmark(12, "45", "Changed", "", "", false, true, "series")
assert(result.success and request.url:match("/bookmarks/45$") and request.body:find("_method=put"))
-- A session can expire after the token was fetched but before the POST.
local node = dofile("tests/support/html.lua").node
local location
require("ssl.https").request = function(req)
    req.sink(location and "" or '<body class="logged-out"></body>')
    if location then return 1, 302, { location = location } end
    return 1, 200, {}
end
parser.parse = function()
    return node(nil, "", {
        ["body.logged-out"] = { node() },
        ["#main form"] = { node({ action = "/users/login" }) },
    })
end
for _, redirect in ipairs({ "/users/login", "https://archiveofourown.org/users/login?return_to=/works/12", false }) do
    location = redirect
    for _, response in ipairs({
        Client:updateBookmark(12, nil, "New"),
        Client:updateBookmark(12, "45", "Changed", "", "", false, true, "series"),
        Client:deleteBookmark("45"),
    }) do
        assert(not response.success and response.auth_required, "A login response must not confirm a bookmark change")
    end
end
location = "/bookmarks/45"
assert(Client:updateBookmark(12, nil, "New").bookmark_id == "45")
location = "/works/12"
assert(Client:deleteBookmark("45").success)

-- The series management menu opens the editor with the existing data, and
-- only closes it after a successful save or deletion.
local UI = {}
package.loaded["ui/uimanager"] = UI
package.loaded.gettext = function(value)
    return value
end
local shown
UI.show = function(_, widget)
    shown = widget
end
UI.close = function() end
local dialog_class = {
    new = function(_, fields)
        fields.onShowKeyboard = function() end
        return fields
    end,
}
package.loaded["ui/widget/buttondialog"] = dialog_class
package.loaded["ui/widget/infomessage"] = dialog_class
package.loaded["ao3lib.ui.bookmark_dialog"] = dialog_class
package.loaded["ao3lib.ao3.network"] = {
    defer = function()
        return false
    end,
}
Client.getUsersSeriesBookmark = function()
    return { success = true, bookmark_id = "45", bookmark_data = { notes = "Saved", private = true } }
end
local saved, deleted
Client.updateBookmark = function(_, id, bid, notes, tags, collections, private, rec, kind)
    saved = { id, bid, notes, tags, collections, private, rec, kind }
    return { success = true }
end
Client.deleteBookmark = function(_, id)
    deleted = id
    return { success = true }
end
local Actions = require("ao3lib.ui.series_actions")
local series = { id = 12, title = "Series" }
local menu = Actions.show({}, series)
assert(menu.buttons[1][1].text == "Manage bookmark…")
menu.buttons[1][1].callback()
local editor = shown
assert(
    editor.title == "Edit Bookmark"
        and editor.current_fanfic.bookmarkID == "45"
        and editor.bookmark_notes_original == "Saved"
        and editor.bookmark_private
)
assert(series.bookmarkID == "45" and Actions.show({}, series).buttons[1][1].text == "Edit Bookmark")
assert(editor.save_dialog_callback({ notes = "New", tags = "T", collections = "C", private = true, rec = false }))
assert(saved[1] == 12 and saved[2] == "45" and saved[8] == "series")
assert(editor.delete_dialog_callback() and deleted == "45")
assert(series.bookmarkID == false and Actions.show({}, series).buttons[1][1].text == "Bookmark series")
Client.getUsersSeriesBookmark = function()
    return { success = true, bookmark_data = {} }
end
Client.updateBookmark = function()
    return { success = true, bookmark_id = "77" }
end
Actions.bookmark(series)
assert(shown.title == "Bookmark series" and shown.save_dialog_callback({}))
assert(series.bookmarkID == "77" and Actions.show({}, series).buttons[1][1].text == "Edit Bookmark")
Client.updateBookmark = function()
    return { success = true }
end
Actions.bookmark(series)
assert(shown.save_dialog_callback({}) and series.bookmarkID == nil)
assert(Actions.show({}, series).buttons[1][1].text == "Manage bookmark…")
print("PASS: series bookmark form validation; create/update destinations; editor and delete")
