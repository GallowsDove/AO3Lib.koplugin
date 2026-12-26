local T = require("ffi/util").template
local UI = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")
local _ = require("gettext")
local M = {}

function M.browse(plugin, name)
    if not plugin or not plugin.fetchFanficsByTag or not name or name == "" then return end
    local Nav = require("ao3lib.ui.navigation")
    local identity = Nav.key("tag", name)
    if Nav.isCurrent(plugin, identity) then return end
    require("ao3lib.ao3.network").run(function()
        if Nav.isCurrent(plugin, identity) then return end
        local success, works, nextPage = plugin:fetchFanficsByTag(name)
        if success and not Nav.isCurrent(plugin, identity) then
            plugin:onShowFanficBrowser(works, nextPage, name, { identity = identity })
        end
    end)
end

function M.show(plugin, kind, name)
    if not name or name == "" then return end
    local blacklist = require("ao3lib.library.blacklist")
    local exists = kind and blacklist.contains(kind, name)
    local dialog
    local buttons = {}
    if plugin and plugin.fetchFanficsByTag then
        buttons[#buttons + 1] = {
            {
                text = _("Browse works"),
                callback = function()
                    UI:close(dialog)
                    M.browse(plugin, name)
                end,
            },
        }
    end
    do
        buttons[#buttons + 1] = {
            {
                text = _("Manage favorite tag…"),
                callback = function()
                    UI:close(dialog)
                    require("ao3lib.ao3.network").run(function()
                        local client = require("ao3lib.ao3.client")
                        local state = client:getFavoriteTagState(name)
                        if not state.success then
                            UI:show(require("ui/widget/infomessage"):new({ text = state.error }))
                            return
                        end
                        local favorite = state.favorite_id ~= nil
                        require("ao3lib.ui.widgets").confirmAction({
                            title = T(
                                favorite and _("Remove %1 from AO3 favorites?") or _("Add %1 to AO3 favorites?"),
                                name
                            ),
                            action = favorite and _("Remove") or _("Add"),
                            wrap = require("ao3lib.ao3.network").wrap,
                            submit = function()
                                local current = state
                                state = { username = current.username, domain = current.domain }
                                local result = client:setFavoriteTag(name, not favorite, current)
                                if not result.success then
                                    UI:show(require("ui/widget/infomessage"):new({ text = result.error }))
                                    return false
                                end
                                require("ao3lib.ao3.favorite_cache").set(name, not favorite)
                                return true
                            end,
                            done = function()
                                UI:show(require("ui/widget/infomessage"):new({
                                    text = favorite and _("Removed from AO3 favorites.")
                                        or _("Added to AO3 favorites."),
                                }))
                            end,
                        })
                    end)
                end,
            },
        }
    end
    if kind then
        buttons[#buttons + 1] = {
            {
                text = exists and _("Already on blacklist") or _("Add to blacklist"),
                enabled = not exists,
                callback = function()
                    blacklist.add(kind, name)
                    UI:close(dialog)
                    UI:show(require("ui/widget/infomessage"):new({
                        text = T(_("Added to blacklist: %1"), name),
                        timeout = 2,
                    }))
                end,
            },
        }
    end
    buttons[#buttons + 1] = {
        {
            text = _("Cancel"),
            callback = function()
                UI:close(dialog)
            end,
        },
    }
    dialog = ButtonDialog:new({ title = name, buttons = buttons })
    UI:show(dialog)
    return dialog
end

return M
