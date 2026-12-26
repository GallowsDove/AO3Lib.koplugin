local H = dofile("tests/support/network.lua")
local UI = require("ui/uimanager")
UI.setDirty = function() end
local shown
UI.show = function(_, w)
    shown = w
end
local Client = require("ao3lib.ao3.client")
local S = require("ao3lib.ui.subscriptions")
local requests, removed = {}, {}
local fail = false
Client.getSubscriptions = function(_, page, kind)
    requests[#requests + 1] = { page = page, kind = kind }
    if fail then return { success = false, error = "Maintenance" } end
    return {
        success = true,
        subscriptions = {
            { kind = "User", target = "Writer", title = "Writer", subscription_id = "9" },
            { kind = "Work", target = "42", title = "Work", subscription_id = "88" },
        },
        next_page = page == 1 and 2 or nil,
    }
end
Client.deleteSubscription = function(_, id)
    removed[#removed + 1] = id
    return { success = true }
end
local profile
local owner = {
    menu_stack = {},
    showUserInfo = function(_, u)
        profile = u
    end,
}
local window = S.show(owner)
window.updateItems = function() end
assert(window.item_table[1].text == "Type: All…")
local detail = { id = "42" }
Client.getWorkMetadata = function()
    return { success = true, work_metadata = detail }
end
owner.onShowFanficBrowser = function(_, works)
    assert(works[1] == detail)
end
window.item_table[4].callback()
assert(detail.subscriptionID == "88")
detail.subscriptionID = false
window.item_table[4].callback()
assert(detail.subscriptionID == false, "A fresh work form takes precedence over an older listing")
window.item_table[3].callback()
assert(profile == "Writer")
window:onMenuHold(window.item_table[3])
assert(#removed == 0 and shown.title == "Unsubscribe from Writer?")
assert(shown.buttons[1][1].text == "Cancel" and shown.buttons[1][2].text == "Unsubscribe")
shown.buttons[1][2].callback()
assert(removed[1] == "9" and #requests == 2)
window.item_table[#window.item_table].callback()
assert(requests[#requests].page == 2)
local old = window.item_table
fail = true
window.item_table[2].callback()
assert(window.item_table == old and shown.text == "Maintenance")
fail = false
window.item_table[1].callback()
assert(shown.buttons[1][1].checked_func() and not shown.buttons[3][1].checked_func())
shown.buttons[3][1].callback()
assert(requests[#requests].kind == "Series" and requests[#requests].page == 1)
window.item_table[1].callback()
assert(shown.buttons[3][1].checked_func() and not shown.buttons[1][1].checked_func())
local user = { username = "Writer" }
assert(S.label(user) == "Manage subscription…")
local row = { subscriptionID = false }
S.link(user, row)
assert(S.label(user) == "Subscribe")
local mutations = 0
Client.getSubscriptionTarget = function()
    return { success = true, target_id = "17", subscription_id = "9" }
end
Client.setSubscription = function(_, kind, id, sub)
    assert(kind == "User" and id == "17" and sub == "9")
    mutations = mutations + 1
    if fail then return { success = false, error = "Offline" } end
    return { success = true }
end
S.manage("User", user, "Writer")
assert(#shown.buttons == 1 and shown.buttons[1][1].is_enter_default)
assert(shown.buttons[1][2].text == "Unsubscribe" and mutations == 0)
local prompt = shown
H.offline()
prompt.buttons[1][2].callback()
prompt.buttons[1][1].callback()
H.connect()
assert(mutations == 0)
prompt = S.manage("User", user, "Writer")
fail = true
prompt.buttons[1][2].callback()
assert(S.label(user) == "Unsubscribe" and S.label(row) == "Unsubscribe")
assert(mutations == 1 and shown.text == "Offline" and not H.closed[prompt])
fail = false
prompt.buttons[1][2].callback()
prompt.buttons[1][2].callback()
assert(mutations == 2 and H.closed[prompt] and shown.text == "Unsubscribed.")
Client.getSubscriptionTarget = function()
    return { success = false, error = "Maintenance" }
end
S.manage("User", user, "Writer")
assert(S.label(user) == "Subscribe" and S.label(row) == "Subscribe")
assert(shown.text == "Maintenance" and mutations == 2)
print(
    "PASS: subscription list, profile navigation, unsubscribe confirmation, pagination, filters, failure retention and explicit author action"
)
-- The successful author change above does not affect the Series filter.
local Nav = require("ao3lib.ui.navigation")
local ticks = {}
UI.nextTick = function(_, fn)
    ticks[#ticks + 1] = fn
end
UI.close = function(_, w)
    if w.onCloseWidget then w:onCloseWidget() end
end
local function tick()
    assert(table.remove(ticks, 1))()
end
local empty = false
Client.getSubscriptions = function(_, page, kind)
    requests[#requests + 1] = { page = page, kind = kind }
    if fail then return { success = false, error = "Maintenance" } end
    return {
        success = true,
        subscriptions = empty and {}
            or { { kind = "User", target = "Writer", title = "Writer", subscription_id = "9" } },
    }
end
local updates = 0
window.updateItems = function()
    updates = updates + 1
end
for _, back in ipairs({ "onClose", "onCloseWithKey" }) do
    local child = {
        onClose = function(self)
            UI:close(self)
        end,
    }
    Nav.bind(owner, child)
    window.page = 3
    local before = #requests
    local rows = window.item_table
    child[back](child)
    assert(#requests == before and #ticks == 0 and updates == 0)
    assert(window.item_table == rows and window.page == 3)
end
Client.setSubscription = function(_, kind)
    assert(kind == "Series")
    return { success = not fail, error = "Offline" }
end
local function changeSeries()
    local prompt = S.confirm("Series", { target_id = "17", subscription_id = "9" }, "Series")
    prompt.buttons[1][2].callback()
end
for _, back in ipairs({ "onClose", "onCloseWithKey" }) do
    local child = {
        onClose = function(self)
            UI:close(self)
        end,
    }
    Nav.bind(owner, child)
    local before = #requests
    changeSeries()
    child[back](child)
    assert(#requests == before, "Refresh must wait until the child is closed")
    tick()
    assert(#requests == before + 1 and requests[#requests].kind == "Series")
    assert(window.page == 3 and updates > 0)
end
-- An unsubscribe made inside the child disappears on return. Failed refreshes
-- preserve the list; a queued refresh after closing the parent does nothing.
local function leaveChild()
    local child = {
        onClose = function(self)
            UI:close(self)
        end,
    }
    Nav.bind(owner, child)
    child:onCloseWithKey()
end
fail = true
changeSeries()
leaveChild()
assert(#ticks == 0, "A failed mutation must not schedule a refresh")
fail = false
empty = true
changeSeries()
leaveChild()
tick()
assert(window.item_table[3].text == "No subscriptions on this page.")
old = window.item_table
changeSeries()
fail = true
leaveChild()
tick()
assert(window.item_table == old and shown.text == "Maintenance")
fail = false
leaveChild()
tick()
assert(window.item_table ~= old, "A failed refresh remains pending")
leaveChild()
assert(#ticks == 0)
S.changed() -- Account switch invalidates all filters.
leaveChild()
local before = #requests
Nav.closeAll(owner)
tick()
assert(#requests == before)
print(
    "PASS: header and hardware Back refresh subscriptions only after relevant changes; filter/position retained; removed items disappear; outages and closed lists are safe"
)
