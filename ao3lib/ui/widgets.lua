-- Shared presentation for AO3 menus and dialogs.
local M = {}

-- Let KOReader position and mirror the arrow without taking over navigation.
function M.submenu(label)
    return require("ui/widget/menu").getMenuText({ text = label, sub_item_table = {} })
end

function M.dialog(label)
    return label .. "…"
end

-- Validate before prompting for Wi-Fi. A failed submission keeps the input for retry.
function M.textInput(options)
    local UI = require("ui/uimanager")
    local _ = require("gettext")
    local dialog, closed
    local function close()
        if closed then return end
        closed = true
        UI:close(dialog)
    end
    local function submit(value)
        if closed then return end
        if options.submit(value) ~= false then close() end
    end
    local run = options.wrap and options.wrap(submit) or submit
    local function confirm()
        local value = dialog:getInputText() or ""
        if options.trim then value = require("util").trim(value) end
        if options.validate and not options.validate(value) then return end
        run(value)
    end
    dialog = require("ui/widget/inputdialog"):new({
        title = options.title,
        input = options.input or "",
        input_type = "text",
        buttons = {
            {
                { text = _("Cancel"), id = "close", callback = close },
                { text = options.confirm_text or _("Enter"), is_enter_default = true, callback = confirm },
            },
        },
    })
    local onCloseWidget = dialog.onCloseWidget
    dialog.onCloseWidget = function(self, ...)
        closed = true
        if onCloseWidget then return onCloseWidget(self, ...) end
    end
    UI:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

function M.login(options)
    local UI = require("ui/uimanager")
    local Network = require("ao3lib.ao3.network")
    local _ = require("gettext")
    local dialog, remember
    local closed = false
    local function finish(success, username)
        if closed then return end
        closed = true
        UI:close(dialog)
        if success then
            options.on_success(username)
        elseif options.on_cancel then
            options.on_cancel()
        end
    end
    local function cancel()
        finish(false)
    end
    local function submit()
        -- A Wi-Fi continuation may resume after the dialog was dismissed.
        if closed then return end
        local fields = dialog:getFields()
        if options.submit(fields[1], fields[2], remember.checked) then finish(true, fields[1]) end
    end
    dialog = require("ui/widget/multiinputdialog"):new({
        title = options.title,
        fields = {
            { text = "", hint = _("Username") },
            { text = "", hint = _("Password"), text_type = "password" },
        },
        buttons = {
            {
                { text = _("Cancel"), id = "close", callback = cancel },
                { text = _("Log In"), callback = Network.wrap(submit) },
            },
        },
    })
    remember = require("ui/widget/checkbutton"):new({ text = _("Remember Me"), checked = true, parent = dialog })
    dialog:addWidget(remember)
    local onCloseWidget = dialog.onCloseWidget
    dialog.onCloseWidget = function(self, ...)
        local cancelled = not closed
        closed = true
        if onCloseWidget then onCloseWidget(self, ...) end
        if cancelled and options.on_cancel then options.on_cancel() end
    end
    UI:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

-- Network submissions return a truthy value on success. Keep the dialog
-- open for retry on failure, and refresh the caller only after closing.
function M.confirmAction(options)
    local UI = require("ui/uimanager")
    local _ = require("gettext")
    local dialog, closed, busy
    local function dismiss()
        closed = true
    end
    local function close()
        if closed then return end
        dismiss()
        UI:close(dialog)
    end
    local function confirm()
        -- A deferred Wi-Fi continuation must not act on a dismissed prompt.
        if closed or busy then return end
        local result = true
        if options.submit then
            busy = true
            local ok, value = pcall(options.submit)
            busy = false
            if not ok then error(value, 0) end
            if not value or closed then return end
            result = value
        end
        close()
        if options.done then options.done(result) end
    end
    dialog = require("ui/widget/buttondialog"):new({
        title = options.title,
        tap_close_callback = dismiss,
        buttons = {
            {
                { text = _("Cancel"), is_enter_default = true, callback = close },
                { text = options.action, callback = options.wrap and options.wrap(confirm) or confirm },
            },
        },
    })
    local onCloseWidget = dialog.onCloseWidget
    dialog.onCloseWidget = function(self, ...)
        dismiss()
        if onCloseWidget then return onCloseWidget(self, ...) end
    end
    UI:show(dialog)
    return dialog
end

function M.confirmDelete(title, onDelete, wrap)
    return M.confirmAction({
        title = title,
        action = require("gettext")("Delete"),
        wrap = wrap,
        done = function()
            onDelete()
        end,
    })
end

-- KOReader needs every row height for variable-height pagination. Measure
-- only new rows, then repaginate for the space left by the current header.
function M.cachedHeights(padding)
    local width, font, layout
    return function(self)
        local w = self.inner_dimen and self.inner_dimen.w
        if not layout or width ~= w or font ~= self.font_size then
            width, font, layout = w, self.font_size, {}
        end
        local missing = {}
        for _, item in ipairs(self.item_table) do
            if item._ao3_layout ~= layout then missing[#missing + 1] = item end
        end
        if #missing > 0 then
            local measure = setmetatable({ item_table = missing }, { __index = self })
            require("ui/widget/menu").setupItemHeights(measure)
            local extra = padding and require("device").screen:scaleBySize(padding) or 0
            for _, item in ipairs(missing) do
                item.height = item.height + extra
                item._ao3_layout = layout
            end
        end
        self.page_items = { {} }
        local page, height = self.page_items[1], 0
        for i, item in ipairs(self.item_table) do
            if #page > 0 and height + item.height > self.available_height then
                page = {}
                self.page_items[#self.page_items + 1] = page
                height = 0
            end
            page[#page + 1] = i
            height = height + item.height
        end
    end
end
local function onMenuHold(_, item)
    if item.hold_callback then item.hold_callback() end
    return true
end
function M.menu(options)
    local defaults = {
        is_borderless = true,
        is_popout = false,
        covers_fullscreen = true,
        with_bottom_line = true,
        linesize = 0,
        title_bar_left_icon = "ao3",
        onMenuHold = onMenuHold,
    }
    local out = {}
    for key, value in pairs(defaults) do
        out[key] = value
    end
    for key, value in pairs(options or {}) do
        out[key] = value
    end
    return out
end
return M
