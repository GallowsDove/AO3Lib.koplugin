local _ = require("gettext")
local UI = require("ui/uimanager")
local Info = require("ui/widget/infomessage")
local Network = require("ao3lib.ao3.network")
local M = {}

local function message(text)
    UI:show(Info:new({ text = text }))
end

function M.markForLater(work, context)
    local result = require("ao3lib.ao3.client"):markForLaterWork(work.id, context.mark_read)
    if not result.success then
        message(result.error)
        return
    end
    work.markedForLater = not context.mark_read
    context.save({ "markedForLater" })
    message(work.markedForLater and _("Work marked for later") or _("Work marked as read"))
end

function M.subscribe(work, context)
    local Client = require("ao3lib.ao3.client")
    local state = Client:getSubscriptionTarget("Work", work.id)
    if not state.success then
        message(state.error)
        return
    end
    -- Honor the action shown when the menu opened, even if the cached ID is stale.
    local id = state.subscription_id
    local subscribed = not not id
    if context.subscribe ~= subscribed then
        local result = Client:setWorkSubscription(work.id, id, state.username, state.form_state)
        if not result.success then
            message(result.error)
            return
        end
        id = result.subscription_id
    end
    work.subscriptionID = id or false
    context.save({ "subscriptionID" })
    message(id and _("Subscribed to work.") or _("Unsubscribed from work."))
end

function M.kudos(work)
    local result = require("ao3lib.ao3.client"):kudosWork(work.id)
    message(result.success and _("Thank you for leaving kudos!") or result.error)
end

function M.bookmark(target, context)
    local Client = require("ao3lib.ao3.client")
    local series = context.kind == "series"
    local result
    if series then
        result = Client:getUsersSeriesBookmark(target.id)
    else
        result = Client:getUsersWorkBookmark(target.id)
    end
    if not result.success then
        message(result.error or _("Could not load bookmark."))
        return
    end

    local current = { id = target.id, title = target.title }
    local function remember(id, values)
        current.bookmarkID = id or false
        if context.save then
            target.bookmarkID = current.bookmarkID
            target.bookmarkContent = values
            context.save({ "bookmarkID", "bookmarkContent" })
        end
    end
    local data = result.bookmark_data or {}
    remember(result.bookmark_id, data)
    local dialog
    dialog = require("ao3lib.ui.bookmark_dialog"):new({
        title = series and _("Bookmark series") or _("Bookmark work"),
        current_fanfic = current,
        bookmark_notes_original = data.notes,
        bookmark_tags_original = data.tags,
        bookmark_collections_original = data.collections,
        bookmark_private = data.private,
        bookmark_rec = data.rec,
        save_dialog_callback = function(values)
            local id = current.bookmarkID
            local saved = Client:updateBookmark(
                target.id,
                id,
                values.notes,
                values.tags,
                values.collections,
                values.private,
                values.rec,
                context.kind,
                result.form_state
            )
            if not saved.success then
                message(saved.error or _("Could not save bookmark."))
                return false
            end
            remember(saved.bookmark_id or id, values)
            message(id and _("Bookmark updated.") or _("Bookmark created."))
            return true
        end,
        delete_dialog_callback = function()
            local deleted = Client:deleteBookmark(current.bookmarkID, result.form_state)
            if not deleted.success then
                message(deleted.error or _("Could not delete bookmark."))
                return false
            end
            remember(false, {})
            message(_("Bookmark deleted."))
            return true
        end,
        search_collections_callback = function(name)
            local found = Client:searchForCollections(name)
            if not found.success then
                message(found.error or _("Could not search collections."))
                return nil
            end
            return found.collections
        end,
    })
    dialog.close_widget_callback = function()
        UI:close(dialog)
    end
    UI:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

function M.managementButtons(work, close, save)
    local context = { save = save, mark_read = work.markedForLater, subscribe = not work.subscriptionID }
    return {
        {
            {
                text = context.mark_read and _("Mark as Read") or _("Mark for Later"),
                callback = Network.wrap(function()
                    close()
                    M.markForLater(work, context)
                end),
            },
        },
        {
            {
                text = context.subscribe and _("Subscribe to work") or _("Unsubscribe from work"),
                callback = Network.wrap(function()
                    close()
                    M.subscribe(work, context)
                end),
            },
        },
        {
            {
                text = work.bookmarkID and _("Edit Bookmark") or _("Bookmark work"),
                callback = Network.wrap(function()
                    if M.bookmark(work, context) then close() end
                end),
            },
        },
    }
end

return M
