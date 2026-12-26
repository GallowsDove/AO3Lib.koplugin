local _ = require("gettext")
local UI = require("ui/uimanager")
local Network = require("ao3lib.ao3.network")
local AccountActions = require("ao3lib.ui.account_actions")
local M = {}
function M.bookmark(series)
    if Network.defer(function()
        M.bookmark(series)
    end) then return end
    return AccountActions.bookmark(series, { kind = "series" })
end

function M.show(owner, series)
    if not series or not series.id then return end
    local dialog
    dialog = require("ui/widget/buttondialog"):new({
        title = series.title or _("Series"),
        buttons = {
            {
                {
                    text = AccountActions.bookmarkLabel(series, true),
                    callback = function()
                        UI:close(dialog)
                        M.bookmark(series)
                    end,
                },
            },
            {
                {
                    text = require("ao3lib.ui.subscriptions").label(series),
                    callback = function()
                        UI:close(dialog)
                        require("ao3lib.ui.subscriptions").manage("Series", series, series.title)
                    end,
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
return M
