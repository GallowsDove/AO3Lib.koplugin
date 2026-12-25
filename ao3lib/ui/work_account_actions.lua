-- Account operations work on metadata, independently of a downloaded EPUB.
local UI = require("ui/uimanager")
local Buttons = require("ui/widget/buttondialog")
local AccountActions = require("ao3lib.ui.account_actions")
local Network = require("ao3lib.ao3.network")
local _ = require("gettext")
local M = {}
function M.buttons(work, close, owner)
    local rows = AccountActions.managementButtons(work, close, function(fields)
        local History = require("ao3lib.library.history")
        local stored = History.checkIfStored(work.id)
        if not stored then return end
        for __, key in ipairs(fields) do
            stored[key] = work[key]
        end
        History.update(stored, false)
    end)

    local function add(text, callback)
        rows[#rows + 1] = {
            {
                text = text,
                callback = function()
                    close()
                    callback()
                end,
            },
        }
    end
    add(
        _("Give kudos to work ♥"),
        Network.wrap(function()
            AccountActions.kudos(work)
        end)
    )
    add(
        _("Read comments"),
        Network.wrap(function()
            require("ao3lib.ui.comments").show(owner, work)
        end)
    )
    add(_("Comment on work"), function()
        require("ao3lib.ui.comments").compose(owner, work)
    end)
    return rows
end

function M.show(work, owner)
    local dialog
    local rows = M.buttons(work, function()
        UI:close(dialog)
    end, owner)
    rows[#rows + 1] = {
        {
            text = _("Cancel"),
            callback = function()
                UI:close(dialog)
            end,
        },
    }
    dialog = Buttons:new({ title = work.title, buttons = rows })
    UI:show(dialog)
    return dialog
end
return M
