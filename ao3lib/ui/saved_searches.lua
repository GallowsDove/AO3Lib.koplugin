local copy = require("ao3lib.core.table").deepCopy
local M = {}
local tag_fields = {
    "fandom_names",
    "characters",
    "relationships",
    "additional_tags",
    "exclude_fandom_names",
    "exclude_characters",
    "exclude_relationships",
    "exclude_additional_tags",
}
local function hasTag(parameters, tag)
    for _, field in ipairs(tag_fields) do
        for _, value in ipairs(parameters[field] or {}) do
            if value == tag then return true end
        end
    end
    return false
end
function M.normalize(parameters)
    local p = copy(parameters or {})
    local changed = false
    if p.main_tag and p.main_tag ~= "" then
        local tag = p.main_tag
        if not hasTag(p, tag) then
            p.additional_tags = p.additional_tags or {}
            p.additional_tags[#p.additional_tags + 1] = tag
        end
        p.main_tag = nil
        changed = true
    end
    return p, changed
end
function M.saved(config)
    local original = config:readSetting("saved_filters", {}) or {}
    local output = copy(original)
    local changed = false
    for key, item in pairs(output) do
        if type(item) == "table" and type(item.parameters) == "table" then
            local parameters, did = M.normalize(item.parameters)
            if did then
                item.parameters = parameters
                changed = true
            end
        end
    end
    if changed then config:saveSetting("saved_filters", output) end
    return output
end
-- Saved searches used to have keys that differed from their display names.
-- Check both to prevent a rename or duplicate from replacing another search.
function M.promptName(config, options)
    local _ = require("gettext")
    local T = require("ffi/util").template
    require("ao3lib.ui.widgets").textInput({
        title = options.title,
        input = options.input,
        confirm_text = options.confirm_text or _("Save"),
        trim = true,
        submit = function(title)
            if title == "" then return false end
            if options.key and title == options.input then return end
            local filters = M.saved(config)
            for key, item in pairs(filters) do
                if key ~= options.key and (key == title or (type(item) == "table" and item.title == title)) then
                    require("ui/uimanager"):show(require("ui/widget/infomessage"):new({
                        text = T(_('A search named "%1" already exists. Choose another name.'), title),
                    }))
                    return false
                end
            end
            return options.submit(title, filters)
        end,
    })
end

function M.sorted(filters)
    local entries = {}
    for key, filter in pairs(filters or {}) do
        if type(filter) == "table" then
            entries[#entries + 1] = { key = key, filter = filter, title = tostring(filter.title or key) }
        end
    end
    table.sort(entries, function(a, b)
        local left, right = a.title:lower(), b.title:lower()
        if left ~= right then return left < right end
        if a.title ~= b.title then return a.title < b.title end
        return tostring(a.key) < tostring(b.key)
    end)
    return entries
end
return M
