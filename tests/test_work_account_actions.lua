dofile("tests/support/network.lua")
local UI = require("ui/uimanager")
local shown, closed
UI.show = function(_, w)
    shown = w
end
UI.close = function(_, w)
    closed = w
end
local H = require("ao3lib.library.history")
local Client = require("ao3lib.ao3.client")
local Actions = require("ao3lib.ui.work_account_actions")
local writes = 0
local stored
H.checkIfStored = function()
    return stored
end
H.update = function(work)
    writes = writes + 1
    assert(work == stored)
end
local target = { success = true, target_id = "123", subscription_id = nil }
local mutations = {}
Client.getSubscriptionTarget = function(_, kind, id)
    assert(kind == "Work" and id == "123")
    return target
end
Client.setWorkSubscription = function(_, id, sub)
    mutations[#mutations + 1] = { id = id, sub = sub }
    return { success = true, subscription_id = not sub and "99" or nil }
end
Client.markForLaterWork = function(_, id, read)
    assert(id == "123" and not read)
    return { success = true }
end
Client.kudosWork = function(_, id)
    assert(id == "123")
    return { success = true }
end
local work = { id = "123", title = "Remote story" }
local function action(rows, label)
    for _, row in ipairs(rows) do
        for _, button in ipairs(row) do
            if button.text == label then return button.callback end
        end
    end
    error("Missing action: " .. label)
end
local function menu()
    local dialog = Actions.show(work)
    local labels = {}
    for _, row in ipairs(dialog.buttons) do
        for _, button in ipairs(row) do
            labels[button.text] = true
        end
    end
    assert(
        labels["Give kudos to work ♥"]
            and labels["Read comments"]
            and labels["Comment on work"]
            and labels["Manage bookmark…"]
    )
    assert(not labels["Delete local copy"] and not labels["Open for reading"] and not labels["Check for updates"])
    return dialog
end
local unknown = menu()
assert(action(unknown.buttons, "Manage reading list…") and action(unknown.buttons, "Manage subscription…"))
Client.setSubscription = function(self, kind, id, sub)
    assert(kind == "Work")
    return self:setWorkSubscription(id, sub)
end
action(unknown.buttons, "Manage subscription…")()
assert(#mutations == 0 and work.subscriptionID == false)
action(shown.buttons, "Subscribe")()
assert(not package.loaded["ao3lib.ui.reader"], "Browser actions should not load the reader")
assert(work.subscriptionID == "99" and #mutations == 1 and not mutations[1].sub and writes == 0)
target.subscription_id = "100" -- account state changed outside this menu
action(menu().buttons, "Unsubscribe from work")()
assert(mutations[2].sub == "100" and work.subscriptionID == false and writes == 0)
-- A stale Subscribe label must never unsubscribe an already-subscribed work.
action(menu().buttons, "Subscribe to work")()
assert(#mutations == 2 and work.subscriptionID == "100")
target = { success = false, error = "Maintenance" }
action(menu().buttons, "Unsubscribe from work")()
assert(#mutations == 2 and shown.text == "Maintenance")
local metadata = {}
Client.getWorkMetadata = function(_, id)
    assert(id == work.id)
    return { success = true, work_metadata = metadata }
end
action(menu().buttons, "Manage reading list…")()
assert(work.markedForLater == nil and shown.text:find("Could not determine"))
metadata.markedForLater = true
action(menu().buttons, "Manage reading list…")()
assert(action(shown.buttons, "Mark as Read"))
action(shown.buttons, "Cancel")()
assert(work.markedForLater == true)
work.markedForLater, metadata.markedForLater = nil, false
action(menu().buttons, "Manage reading list…")()
assert(work.markedForLater == false)
action(shown.buttons, "Mark for Later")()
assert(work.markedForLater and writes == 0, "Remote account actions must not create a downloaded-library entry")
stored = {
    id = "123",
    path = "/books/story.epub",
    read = true,
    bookmarkContent = { notes = "Preserve me" },
    chapter_data = {
        { read = true },
    },
}
work.markedForLater = false
action(menu().buttons, "Mark for Later")()
assert(writes == 1 and stored.markedForLater and stored.read and stored.chapter_data[1].read)
assert(stored.bookmarkContent.notes == "Preserve me" and stored.subscriptionID == nil)
-- Title holds use the same account menu regardless of download state; taps
-- on downloaded titles still open the existing local-management menu.
local Browser = require("ao3lib.ui.work_browser")
Browser.Fanfic = {}
local WorkModel = require("ao3lib.ui.work_model")
local title = WorkModel.new(Browser, work).title
title.hold_callback()
assert(action(shown.buttons, "Unsubscribe from work"))
title.callback()
assert(shown.buttons[1][1].text == "Check for updates")
stored = nil
title = WorkModel.new(Browser, work).title
title.hold_callback()
assert(action(shown.buttons, "Mark as Read"))
print(
    "PASS: account-only title menu; subscribe/unsubscribe with live IDs; stale state and outages; remote-only actions; preserving downloaded state; unchanged short tap"
)

local Comments = require("ao3lib.ui.comments")
local showComments = Comments.show
local commentOwner, commentWork
Comments.show = function(owner, work)
    commentOwner, commentWork = owner, work
end
local owner = { menu_stack = {} }
local account = Actions.show(work, owner)
action(account.buttons, "Read comments")()
assert(commentOwner == owner and commentWork == work)
Comments.show = showComments

-- Reader and browser actions both honor the displayed intent and the live ID.
local Reader = require("ao3lib.ui.reader")
stored = { id = "123", subscriptionID = "stale", title = "Local story", chapter_data = { { read = true } } }
Reader.current_fanfic = stored
local function readerAction(label)
    return action(Reader:workManagementButtons(function() end), label)
end
target = { success = true, subscription_id = "live" }
local unsubscribe = readerAction("Unsubscribe from work")
Reader.current_fanfic = { id = "456" }
unsubscribe()
assert(#mutations == 3 and mutations[3].sub == "live" and not stored.subscriptionID)
assert(Reader.current_fanfic.subscriptionID == nil and writes == 2)
Reader.current_fanfic = stored
readerAction("Subscribe to work")()
assert(#mutations == 3 and stored.subscriptionID == "live" and writes == 3)
target = { success = false, error = "Maintenance" }
readerAction("Unsubscribe from work")()
assert(shown.text == "Maintenance" and stored.subscriptionID == "live" and writes == 3 and #mutations == 3)

-- Use the fetched bookmark ID even when the listing had no bookmark.
package.loaded["ao3lib.ui.bookmark_dialog"] = {
    new = function(_, options)
        options.onShowKeyboard = function() end
        return options
    end,
}
Client.getUsersWorkBookmark = function(_, id)
    assert(id == "123")
    return { success = true, bookmark_id = "42", bookmark_data = { notes = "Original" } }
end
local saved = false
Client.updateBookmark = function(_, id, bookmark_id, notes, tags, collections, private, rec, kind)
    assert(id == "123" and bookmark_id == "42" and notes == "Changed" and kind ~= "series")
    return { success = saved, error = "Could not save" }
end
Client.deleteBookmark = function(_, id)
    assert(id == "42")
    return { success = true }
end
action(menu().buttons, "Manage bookmark…")()
local editor = shown
assert(editor.bookmark_notes_original == "Original" and stored.bookmarkID == "42")
assert(not editor.save_dialog_callback({ notes = "Changed" }))
assert(stored.bookmarkContent.notes == "Original" and writes == 4)
saved = true
assert(editor.save_dialog_callback({ notes = "Changed" }))
assert(work.bookmarkID == "42" and stored.bookmarkContent.notes == "Changed" and writes == 5)
readerAction("Edit Bookmark")()
assert(shown.delete_dialog_callback())
assert(stored.bookmarkID == false and not next(stored.bookmarkContent) and stored.chapter_data[1].read)
assert(readerAction("Bookmark work"))
print("PASS: shared reader and browser actions preserve intent, target work and bookmark state")
