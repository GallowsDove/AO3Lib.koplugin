local H = dofile("tests/support/network.lua")
local MutedUsers = require("ao3lib.ui.muted_users")
local requests, remembered, refreshed = {}, 0, 0
local success = true
package.loaded["ao3lib.ao3.client"] = {
    setMutedUser = function(_, name, muted)
        assert(name == "Writer")
        requests[#requests + 1] = muted
        return { success = success, error = "Offline" }
    end,
}
package.loaded["ao3lib.ao3.mute_cache"] = {
    discardSnapshot = function() end,
    remember = function()
        remembered = remembered + 1
    end,
}
local function open(muted)
    MutedUsers.change("Writer", muted, function()
        refreshed = refreshed + 1
    end)
    return H.lastShown()
end
for _, muted in ipairs({ true, false }) do
    for _, dismiss in ipairs({ "cancel", "back", "close" }) do
        H.offline()
        local dialog = open(muted)
        dialog.buttons[1][2].callback()
        if dismiss == "cancel" then
            dialog.buttons[1][1].callback()
        elseif dismiss == "back" then
            dialog.tap_close_callback()
        else
            dialog:onCloseWidget()
        end
        H.connect()
        assert(#requests == 0 and remembered == 0 and refreshed == 0, "Dismissed mute prompt ran after reconnect")
    end
end
success = false
local dialog = open(false)
local confirm = dialog.buttons[1][2].callback
confirm()
assert(#requests == 1 and not H.closed[dialog] and remembered == 0 and refreshed == 0)
success = true
confirm()
confirm()
assert(#requests == 2 and requests[2] == false and H.closed[dialog] and remembered == 1 and refreshed == 1)
print("PASS: cancelled mute and unmute requests stay cancelled; failed requests can be retried")

-- A profile opened after the highlight refresh needs no network lookup.
package.loaded["ao3lib.ao3.mute_cache"] = nil
local cache = require("ao3lib.ao3.mute_cache")
local list = {
    success = true,
    username = "Me",
    domain = "https://archiveofourown.org",
    fetched_at = os.time(),
    users = { { name = "Writer", id = "42" } },
}
assert(MutedUsers.label("Writer") == "Mute / unmute user…")
cache.remember(list)
assert(not MutedUsers.label("me"))
assert(not MutedUsers.manage("ME") and H.lastShown().text == "You cannot mute yourself.")
assert(not MutedUsers.change("Me", true, nil, list) and H.lastShown().text == "You cannot mute yourself.")
assert(MutedUsers.label("writer") == "Unmute user")
local confirmed
package.loaded["ao3lib.ao3.client"].setMutedUser = function(_, name, muted, current)
    assert(name == "writer" and not muted and current.users[1].id == "42")
    confirmed = true
    return { success = true, username = "Me", domain = list.domain, fetched_at = os.time(), users = {} }
end
local prompt = MutedUsers.manage("writer")
assert(prompt.buttons[1][2].text == "Unmute" and not confirmed)
prompt.buttons[1][2].callback()
assert(confirmed and not cache.contains("Writer") and MutedUsers.label("writer") == "Mute user")
assert(MutedUsers.manage("Writer").buttons[1][2].text == "Mute")
