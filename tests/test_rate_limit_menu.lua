local H = dofile("tests/support/network.lua")
local now = os.time()
os.time = function()
    return now
end
local Limit = require("ao3lib.ao3.rate_limit")
local Menu = require("ao3lib.ui.menu")
local paints = 0
function H.Class:updateItems() end
function H.UI:setDirty()
    paints = paints + 1
end
Limit.received({ ["Retry-After"] = "70" })
local home = Menu:show({ menu_stack = {} })
assert(home.limit_row and home.item_table[#home.item_table] == home.limit_row)
assert(home.limit_row.text:find(os.date("%X", now + 70), 1, true))
assert(#H.tasks == 1 and H.delays[1] == 70)
now = now + 11
home.limit_row.callback()
assert(H.lastShown().text:find("0 min 59 sec", 1, true))
now = now + 59
for _, expire in ipairs(H.tasks) do
    expire()
end
assert(not home.limit_row and #home.item_table == 5)
Limit.received({})
home:refreshLimit()
assert(home.limit_row)
home:onCloseWidget()
local before = paints
H.tasks[#H.tasks]()
assert(before == paints)
print("PASS: live menu countdown, expiry and closed-menu timer cleanup")
