local UI = require("ui/uimanager")
local Config = require("ao3lib.core.config")
local ButtonDialog = require("ui/widget/buttondialog")
local _ = require("gettext")
local M = {}
function M.show()
    local dialog
    dialog = ButtonDialog:new({
        title = _("Work view controls") .. "\n\n" .. require("ao3lib.ui.bindings").help() .. "\n\n" .. _(
            "Swipe left or right, or use the page buttons, to browse works."
        ),
        buttons = {
            {
                {
                    text = _("Show again later"),
                    callback = function()
                        UI:close(dialog)
                    end,
                },
                {
                    text = _("Got it"),
                    callback = function()
                        Config:saveSetting("work_view_controls_seen", true)
                        UI:close(dialog)
                    end,
                },
            },
        },
    })
    UI:show(dialog)
    return dialog
end
function M.showIfNeeded()
    if not Config:readSetting("work_view_controls_seen", false) then return M.show() end
end
return M
