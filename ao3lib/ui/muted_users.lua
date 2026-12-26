local T = require("ffi/util").template
local UI = require("ui/uimanager")
local Network = require("ao3lib.ao3.network")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local _ = require("gettext")
local M = {}
local function report(result)
    if not result.success then
        UI:show(InfoMessage:new({ text = result.error or _("Could not update muted users.") }))
        return false
    end
    require("ao3lib.ao3.mute_cache").remember(result)
    return true
end
function M.manage(name, done, dialog)
    local cache = require("ao3lib.ao3.mute_cache")
    local list = cache.snapshot()
    if not list then
        list = require("ao3lib.ao3.client"):getMutedUsers()
        if not report(list) then return end
    end
    if dialog then UI:close(dialog) end
    return M.change(name, not cache.contains(name), done, list)
end

function M.change(name, muted, done, list)
    return require("ao3lib.ui.widgets").confirmAction({
        title = T(muted and _("Mute user %1?") or _("Unmute user %1?"), name),
        action = muted and _("Mute") or _("Unmute"),
        wrap = Network.wrap,
        submit = function()
            local current = list
            -- Retry with fresh data while keeping the original account guard.
            list = current and { username = current.username, domain = current.domain }
            require("ao3lib.ao3.mute_cache").discardSnapshot()
            local result = require("ao3lib.ao3.client"):setMutedUser(name, muted, current)
            if report(result) then return result end
        end,
        done = done,
    })
end
function M.show(owner)
    Network.run(function()
        local result = require("ao3lib.ao3.client"):getMutedUsers()
        if not report(result) then return end
        local menu = owner.menuWidget
        local render
        local function refresh(updated)
            result = updated
            menu:switchItemTable(nil, render())
            menu:updateItems()
        end
        render = function()
            local rows = {
                {
                    text = _("Mute user…"),
                    callback = function()
                        local input
                        input = InputDialog:new({
                            title = _("AO3 username to mute"),
                            input = "",
                            buttons = {
                                {
                                    {
                                        text = _("Cancel"),
                                        callback = function()
                                            UI:close(input)
                                        end,
                                    },
                                    {
                                        text = _("Next"),
                                        callback = function()
                                            local name = (input:getInputText() or ""):match("^%s*(.-)%s*$")
                                            if name ~= "" then
                                                UI:close(input)
                                                M.change(name, true, refresh, result)
                                            end
                                        end,
                                    },
                                },
                            },
                        })
                        UI:show(input)
                        input:onShowKeyboard()
                    end,
                },
            }
            for _, entry in ipairs(result.users) do
                local name = entry.name
                rows[#rows + 1] = {
                    text = name,
                    callback = function()
                        M.change(name, false, refresh, result)
                    end,
                }
            end
            if #result.users == 0 then rows[#rows + 1] = { text = _("No muted users."), enabled = false } end
            return rows
        end
        menu:goDownInMenu(_("Muted AO3 users"), render())
    end)
end
return M
