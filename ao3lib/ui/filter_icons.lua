local M = {}
local Saved = require("ao3lib.ui.saved_searches")
local default_icon = "\u{f0b0}"
local icons = {
    { "\u{f005}", "\u{f004}", "\u{f02e}", "\u{f02d}", "\u{f02b}" },
    { "\u{f0e7}", "\u{f06d}", "\u{f135}", "\u{f0c0}", "\u{f11b}" },
}
function M.decorate(row, filter, title)
    local icon = type(filter.icon) == "string" and filter.icon ~= "" and filter.icon or default_icon
    local name = icon:match("^%[icon=([^%]/]+)%]$")
    row.state, row.indent = nil, nil
    if name then
        local screen = require("device").screen
        local size = screen:scaleBySize(20)
        local image = require("ui/widget/iconwidget"):new({ icon = name, width = size, height = size, alpha = true })
        if image.file ~= "resources/icons/icon-not-found.svg" then
            -- Menu indents both the state widget and the label. Move only
            -- the image back into the reserved space before the label.
            row.indent = size + screen:scaleBySize(6)
            row.state = require("ui/widget/horizontalgroup"):new({
                require("ui/widget/horizontalspan"):new({ width = -row.indent }),
                image,
            })
            row.text = title
            return row
        end
        icon = default_icon
    end
    row.text = icon .. " " .. title
    return row
end

local function parseIcon(input)
    local util = require("util")
    local text = util.trim(input or "")
    local hex = text:match("^[Uu]%+(%x+)$")
    if hex then
        local code = tonumber(hex, 16)
        if #hex > 6 or code > 0x10ffff or (code >= 0xd800 and code <= 0xdfff) then return end
        text = util.unicodeCodepointToUtf8(code)
    end
    if not text:match("^" .. util.UTF8_CHAR_PATTERN .. "$") or text:find("[%c%s]") then return end
    return text
end

function M.chooseIcon(config, key, refresh)
    local filter = Saved.saved(config)[key]
    if not filter then return end
    local UI = require("ui/uimanager")
    local _ = require("gettext")
    local dialog
    local function selectIcon(icon)
        if dialog then UI:close(dialog) end
        if icon == default_icon then icon = nil end
        local filters = Saved.saved(config)
        if not filters[key] then return end
        filters[key].icon = icon
        config:saveSetting("saved_filters", filters)
        refresh(icon)
    end
    local ok, library = pcall(require, "lib/bookshelf_icons_library")
    local buttons = {}
    if ok and type(library.show) == "function" then
        local function openLibrary()
            if dialog then
                UI:close(dialog)
                dialog = nil
            end
            library:show(selectIcon, { dynamic = false, svg = true })
        end
        if not filter.icon then return openLibrary() end
        buttons[1] = { { text = _("Choose icon…"), callback = openLibrary } }
        buttons[2] = {
            {
                text = _("Restore default icon"),
                callback = function()
                    selectIcon(nil)
                end,
            },
        }
    else
        local function custom()
            local input
            input = require("ui/widget/inputdialog"):new({
                title = _("Enter one symbol or a Unicode code (e.g. U+2605)"),
                input = not (filter.icon or ""):match("^%[icon=") and filter.icon or "",
                input_type = "text",
                buttons = {
                    {
                        {
                            text = _("Cancel"),
                            callback = function()
                                UI:close(input)
                            end,
                        },
                        {
                            text = _("Save"),
                            is_enter_default = true,
                            callback = function()
                                local icon = parseIcon(input:getInputText())
                                if not icon then
                                    UI:show(require("ui/widget/infomessage"):new({
                                        text = _("Enter a single symbol or a valid U+ code."),
                                    }))
                                    return
                                end
                                UI:close(input)
                                selectIcon(icon)
                            end,
                        },
                    },
                },
            })
            UI:show(input)
            input:onShowKeyboard()
        end
        for __, group in ipairs(icons) do
            local row = {}
            for __, icon in ipairs(group) do
                row[#row + 1] = {
                    text = icon,
                    callback = function()
                        selectIcon(icon)
                    end,
                }
            end
            buttons[#buttons + 1] = row
        end
        buttons[#buttons + 1] = {
            {
                text = default_icon .. " " .. _("Default"),
                callback = function()
                    selectIcon(nil)
                end,
            },
            { text = _("Custom…"), callback = custom },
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
    dialog = require("ui/widget/buttondialog"):new({ title = tostring(filter.title or key), buttons = buttons })
    UI:show(dialog)
end
return M
