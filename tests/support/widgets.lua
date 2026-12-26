-- Minimal KOReader widgets and a UI queue owned by this test.
dofile("tests/support/i18n.lua")
local function stub(name, value)
    package.loaded[name] = value
end
local Class = {}
function Class.getMenuText(item)
    return item.text .. (item.sub_item_table and " ▸" or "")
end
function Class:extend(t)
    return setmetatable(t, { __index = self })
end
function Class:new(t)
    t = t or {}
    t.items_per_page = t.items_per_page or 20
    t.pages = t.pages or 1
    return setmetatable(t, { __index = self })
end
function Class:addWidget(w)
    self.extra_widget = w
end
function Class:onShowKeyboard() end
function Class:onCloseKeyboard() end
function Class:getInputText()
    return self.input
end
function Class:getFields()
    return self.fields
end
function Class:_populateItems() end
function Class:onClose() end
local shown, closed, tasks, task_delays = {}, {}, {}, {}
local UI = {
    show = function(_, w)
        shown[#shown + 1] = w
    end,
    close = function(_, w)
        closed[w] = true
    end,
    scheduleIn = function(_, delay, callback)
        tasks[#tasks + 1] = callback
        task_delays[#task_delays + 1] = delay
    end,
    nextTick = function(_, callback)
        tasks[#tasks + 1] = callback
    end,
}
stub("ui/uimanager", UI)
local function lastShown()
    return shown[#shown]
end
for _, name in ipairs({
    "ui/widget/menu",
    "ui/widget/inputdialog",
    "ui/widget/multiinputdialog",
    "ui/widget/checkbutton",
    "ui/widget/buttondialog",
    "ui/widget/keyvaluepage",
    "ui/widget/infomessage",
    "ui/widget/confirmbox",
    "ui/widget/notification",
    "ui/widget/container/widgetcontainer",
    "ui/widget/textboxwidget",
    "ui/widget/inputtext",
    "ui/widget/button",
    "ui/widget/horizontalgroup",
}) do
    stub(name, Class)
end
stub("device", {})
stub("ui/font", {
    getFace = function()
        return {}
    end,
})
stub("ui/size", {})
function Class:getTextHeight()
    return 20
end

return {
    Class = Class,
    UI = UI,
    shown = shown,
    closed = closed,
    tasks = tasks,
    delays = task_delays,
    lastShown = lastShown,
}
