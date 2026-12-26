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
    local buttons = {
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
                text = require("ao3lib.ui.subscriptions").label(user),
                callback = function()
                    UI:close(dialog)
                    require("ao3lib.ui.subscriptions").manage("User", user, user.pseud)
                end,
            },
        },
    }
    local mutes = require("ao3lib.ui.muted_users")
    local mute_label = mutes.label(user.username)
    if mute_label then
        buttons[#buttons + 1] = {
            {
                text = mute_label,
                callback = require("ao3lib.ao3.network").wrap(function()
                    mutes.manage(user.username, changed, dialog)
                end),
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
    dialog = Buttons:new({
        title = user.pseud and user.pseud ~= user.username and (user.pseud .. " (" .. user.username .. ")")
            or user.username,
        buttons = buttons,
    })
    UI:show(dialog)
    return dialog
end
function M.chooseAuthor(owner, authors, hold)
    local function select(author)
        if hold then
            M.show(author, owner)
        else
            owner:showUserInfo(author.username, author.pseud, author)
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
        owner.fanfic:showUserInfo(user.username, user.pseud, user)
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
