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
