local Network = require("ao3lib.ao3.network")
local Widgets = require("ao3lib.ui.widgets")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local FanficSearch = {}

function FanficSearch:show(onSearchCallback)
    Widgets.textInput({
        title = _("Search work by ID"),
        confirm_text = _("Search"),
        trim = true,
        validate = function(value)
            if value:match("^%d+$") and value:match("[1-9]") then return true end
            UIManager:show(InfoMessage:new({ text = _("Enter a valid AO3 work ID.") }))
            return false
        end,
        wrap = Network.wrap,
        submit = onSearchCallback,
    })
end

return FanficSearch
