local UI = package.loaded["ui/uimanager"]
local visible = {}
UI.show = function(_, window)
    visible[window] = true
    if window.onShow then window:onShow() end
end
UI.close = function(_, window)
    visible[window] = nil
    if window.onCloseWidget then window:onCloseWidget() end
end
UI.setDirty = function() end
local Class = {}
function Class:extend(fields)
    return setmetatable(fields, { __index = self })
end
function Class:new(fields)
    fields = setmetatable(fields or {}, { __index = self })
    if fields.init then fields:init() end
    return fields
end
function Class:getSize()
    return { w = self.width or 600, h = self.height or 90 }
end
function Class:getHeight()
    return 45
end
for _, name in ipairs({
    "ui/geometry",
    "ui/widget/container/framecontainer",
    "ui/widget/verticalgroup",
    "ui/widget/container/centercontainer",
    "ui/widget/titlebar",
    "ui/widget/focusmanager",
    "ui/widget/button",
    "ui/widget/horizontalgroup",
    "ui/widget/horizontalspan",
}) do
    package.loaded[name] = Class
end
local scrollers = {}
local H = { Class = Class, visible = visible, scrollers = scrollers, innerScrolls = 0 }
package.loaded["ui/widget/scrollhtmlwidget"] = {
    new = function(_, fields)
        local keys = package.loaded.device.input.group
        fields.key_events = { ScrollDown = { { keys.PgFwd } }, ScrollUp = { { keys.PgBack } } }
        fields.onScrollDown = function()
            H.innerScrolls = H.innerScrolls + 1
            return true
        end
        fields.onScrollUp = fields.onScrollDown
        scrollers[#scrollers + 1] = fields
        return setmetatable(fields, { __index = Class })
    end,
}
package.loaded["ui/bidi"] = {
    mirroredUILayout = function()
        return false
    end,
}
package.loaded.device = {
    hasKeys = function()
        return true
    end,
    isTouchDevice = function()
        return false
    end,
    input = { group = { PgFwd = { "LPgFwd", "RPgFwd" }, PgBack = { "LPgBack", "RPgBack" } } },
    screen = {
        getWidth = function()
            return 600
        end,
        getHeight = function()
            return 800
        end,
        scaleBySize = function(_, n)
            return n
        end,
    },
}
package.loaded["ffi/blitbuffer"] = { COLOR_WHITE = 0 }
return H
