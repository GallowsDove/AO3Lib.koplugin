-- Resolve at gesture time so existing pages pick up settings changes without
-- reading the settings file for every row or tag while rendering.
local _ = require("gettext")
local M = {}
local definitions = {
    { id = "work", label = _("Work title"), open = _("Download or manage work"), menu = _("AO3 account actions") },
    { id = "author", label = _("Author"), open = _("Open profile"), menu = _("Author actions") },
    { id = "series", label = _("Series"), open = _("Open series"), menu = _("Series actions") },
    { id = "tag", label = _("Tag"), open = _("Browse works"), menu = _("Tag actions"), tap = "menu", hold = "none" },
    {
        id = "filter",
        label = _("Saved search"),
        open = _("Run search"),
        menu = _("Search actions"),
        edit = _("Edit search"),
    },
    { id = "user", label = _("User"), open = _("Open profile"), menu = _("User actions") },
    { id = "subscription", label = _("Subscription"), open = _("Open item"), menu = _("Subscription actions") },
}
local by_id = {}
for __, definition in ipairs(definitions) do
    by_id[definition.id] = definition
end

local function saved()
    local values = require("ao3lib.core.config"):readSetting("bindings", {})
    return type(values) == "table" and values or {}
end

local function resolve(def, gesture, values)
    local value = values[def.id .. "_" .. gesture]
    if value == "open" or value == "menu" or value == "none" or (value == "edit" and def.edit) then return value end
    return def[gesture] or (gesture == "tap" and "open" or "menu")
end

function M.hint(id)
    local T = require("ffi/util").template
    local def, values = by_id[id], saved()
    local tap, hold = resolve(def, "tap", values), resolve(def, "hold", values)
    local hint = T(_("Tap: %1 · Long press: %2"), def[tap] or _("Do nothing"), def[hold] or _("Do nothing"))
    return hint, tap == "menu" or hold == "menu", tap == "open" or hold == "open"
end

function M.pair(id, open, menu, edit)
    if not open and not menu then return end
    local function run(gesture)
        local action = resolve(by_id[id], gesture, saved())
        if action == "open" and open then
            open()
            return true
        end
        if action == "menu" and menu then
            menu()
            return true
        end
        if action == "edit" and edit then
            edit()
            return true
        end
        return false
    end
    return function()
        return run("tap")
    end, function()
        return run("hold")
    end
end

function M.row(id, row)
    row.callback, row.hold_callback = M.pair(id, row.callback, row.hold_callback, row.edit_callback)
    return row
end

-- Comments and public bookmarks expose user links rather than menu rows.
function M.userLink(owner, user, gesture)
    if not user or not user.username then return false end
    local action = resolve(by_id.user, gesture, saved())
    local pseud = user.pseud or user.username
    if action == "open" then
        require("ao3lib.ao3.network").run(function()
            owner:showUserInfo(user.username, pseud)
        end)
    elseif action == "menu" then
        require("ao3lib.ui.user_actions").show({ username = user.username, pseud = pseud }, owner)
    else
        return false
    end
    return true
end

function M.options()
    local options = {}
    local current = saved()
    for __, def in ipairs(definitions) do
        local choices = { { "open", def.open }, { "menu", def.menu } }
        if def.edit then choices[#choices + 1] = { "edit", def.edit } end
        choices[#choices + 1] = { "none", _("Do nothing") }
        for __, gesture in ipairs({ "tap", "hold" }) do
            local key = def.id .. "_" .. gesture
            options[#options + 1] = {
                text = def.label .. " · " .. (gesture == "tap" and _("Tap") or _("Long press")),
                type = "Choice",
                choices = choices,
                value = function()
                    return resolve(def, gesture, current)
                end,
                save = function(value)
                    local values = saved()
                    values[key] = value
                    require("ao3lib.core.config"):saveSetting("bindings", values)
                end,
            }
        end
    end
    return options
end

function M.help()
    local values = saved()
    local lines = {}
    for __, id in ipairs({ "work", "author", "series", "tag" }) do
        local def = by_id[id]
        local function label(gesture)
            return def[resolve(def, gesture, values)] or _("Do nothing")
        end
        lines[#lines + 1] = def.label
            .. "\n"
            .. _("Tap")
            .. " — "
            .. label("tap")
            .. "\n"
            .. _("Long press")
            .. " — "
            .. label("hold")
    end
    return table.concat(lines, "\n\n")
end
return M
