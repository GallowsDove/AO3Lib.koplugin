local UI = require("ui/uimanager")
local Buttons = require("ui/widget/buttondialog")
local Info = require("ui/widget/infomessage")
local Bookmarks = require("ao3lib.users.bookmarks")
local T = require("ffi/util").template
local _ = require("gettext")
local M = {}
function M.bookmarkLabel(bookmarked)
    return bookmarked and _("Remove user bookmark") or _("Bookmark user")
end
function M.toggle(user, changed)
    local was = Bookmarks.contains(user.username)
    local function apply()
        Bookmarks.set(user.username, user.pseud, not was)
        UI:show(Info:new({
            text = was and T(_("User: '%1' has been removed from your bookmarks."), user.username)
                or T(_("User: '%1' has been added to your bookmarks."), user.username),
        }))
        if changed then changed() end
    end
    if was then
        return require("ao3lib.ui.widgets").confirmDelete(
            T(_("Delete the local bookmark for user '%1'?"), user.username),
            apply
        )
    end
    apply()
end
function M.show(user, owner, changed)
    local dialog
    dialog = Buttons:new({
        title = user.pseud ~= user.username and (user.pseud .. " (" .. user.username .. ")") or user.username,
        buttons = {
            {
                {
                    text = M.bookmarkLabel(Bookmarks.contains(user.username)),
                    callback = function()
                        UI:close(dialog)
                        M.toggle(user, changed)
                    end,
                },
            },
            {
                {
                    text = _("Manage subscription"),
                    callback = function()
                        UI:close(dialog)
                        require("ao3lib.ui.subscriptions").manage(owner, "User", user.username, user.pseud)
                    end,
                },
            },
            {
                {
                    text = _("Manage mute"),
                    callback = require("ao3lib.ao3.network").wrap(function()
                        local result = require("ao3lib.ao3.client"):getMutedUsers()
                        if not result.success then
                            UI:show(Info:new({ text = result.error }))
                            return
                        end
                        local muted = false
                        for __, entry in ipairs(result.users) do
                            if entry.name:lower() == user.username:lower() then
                                muted = true
                                break
                            end
                        end
                        require("ao3lib.ao3.mute_cache").remember(result)
                        UI:close(dialog)
                        require("ao3lib.ui.muted_users").change(user.username, not muted, changed, result)
                    end),
                },
            },
            {
                {
                    text = _("Cancel"),
                    callback = function()
                        UI:close(dialog)
                    end,
                },
            },
        },
    })
    UI:show(dialog)
    return dialog
end
function M.chooseAuthor(owner, authors, hold)
    local function select(author)
        if hold then
            M.show(author, owner)
        else
            owner:showUserInfo(author.username, author.pseud)
        end
    end
    if #authors == 1 then return select(authors[1]) end
    if #authors == 0 then return end
    local dialog, buttons = {}, {}
    for _, author in ipairs(authors) do
        buttons[#buttons + 1] = {
            {
                text = author.name,
                callback = function()
                    UI:close(dialog)
                    select(author)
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
    dialog = Buttons:new({ title = _("Choose author"), buttons = buttons })
    UI:show(dialog)
end
function M.row(user, owner, text, changed)
    local function open()
        owner.fanfic:showUserInfo(user.username, user.pseud, owner.menuWidget)
    end
    return require("ao3lib.ui.bindings").row("user", {
        text = text,
        callback = open,
        hold_callback = function()
            M.show(user, owner.fanfic, changed)
        end,
    })
end
return M
