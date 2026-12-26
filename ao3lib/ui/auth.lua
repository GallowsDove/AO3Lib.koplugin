-- Suspend the caller before any account submission, then continue it only
-- after an explicit successful login. No password is saved on disk.
local _ = require("gettext")
local M = {}
local pending = false
function M.recover(client)
    if pending then return false end
    -- A fresh GET sends persistent remember-me cookies and accepts any new
    -- session cookie AO3 issues. Unavailability must never trigger a prompt.
    local status = client:getSessionStatus(true)
    if not status.success then return false end
    if status.logged_in then return true end
    local co = coroutine.running()
    if not co then return false end
    pending = true
    local UI = require("ui/uimanager")
    local function resume(ok)
        pending = false
        UI:nextTick(function()
            local resumed, err = coroutine.resume(co, ok)
            if not resumed then require("ao3lib.core.logger").warn("AO3 login continuation failed:", err) end
        end)
    end
    require("ao3lib.ui.widgets").login({
        title = _("Sign in to continue"),
        submit = function(username, password, remember)
            local result = client:startLoggedInSession(username, password, remember)
            if not result.success then UI:show(require("ui/widget/infomessage"):new({ text = result.error })) end
            return result.success
        end,
        on_success = function()
            resume(true)
        end,
        on_cancel = function()
            resume(false)
        end,
    })
    return coroutine.yield()
end
return M
