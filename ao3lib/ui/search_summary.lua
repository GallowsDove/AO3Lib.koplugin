local T = require("ffi/util").template
local _ = require("gettext")
local M = {}

-- KOReader reserves the entire mandatory column before sizing the menu label.
function M.fit(menu, text, compact)
    if not text or not menu.item_dimen then return text end
    local size = menu.items_mandatory_font_size or (menu.font_size - 4)
    local widget = require("ui/widget/textwidget"):new({
        text = text,
        face = require("ui/font"):getFace("infont", size),
    })
    local width = widget:getWidth()
    widget:free()
    if width > menu.item_dimen.w / 2 then return compact end
    return text
end

local function active(value)
    return value ~= nil and value ~= ""
end

local function summary(parts)
    if #parts == 0 then return end
    return table.concat(parts, " · "), T(_("Active: %1"), #parts)
end

function M.info(filter)
    local parts = {}
    if active(filter.language_id) then
        parts[#parts + 1] = require("ui/language"):getLanguageName(filter.language_id)
    end
    if filter.completion_status == "T" then
        parts[#parts + 1] = _("Complete")
    elseif filter.completion_status == "F" then
        parts[#parts + 1] = _("In progress")
    end
    if active(filter.work_title) then parts[#parts + 1] = T(_("Title: %1"), filter.work_title) end
    if filter.crossovers == "F" then
        parts[#parts + 1] = _("Exclude crossovers")
    elseif filter.crossovers == "T" then
        parts[#parts + 1] = _("Only crossovers")
    end
    if tostring(filter.single_chapter) == "1" then parts[#parts + 1] = _("Single Chapter") end
    if active(filter.word_count) then parts[#parts + 1] = T(_("Words: %1"), filter.word_count) end
    if active(filter.date_from) then parts[#parts + 1] = T(_("From %1"), filter.date_from) end
    if active(filter.date_to) then parts[#parts + 1] = T(_("To %1"), filter.date_to) end
    return summary(parts)
end

local tag_fields = { "fandom_names", "warnings", "categories", "characters", "relationships", "additional_tags" }

function M.tags(filter)
    local included = active(filter.rating) and 1 or 0
    local excluded = 0
    for _, field in ipairs(tag_fields) do
        if filter[field] then included = included + #filter[field] end
        local exclusions = filter["exclude_" .. field]
        if exclusions then excluded = excluded + #exclusions end
    end
    if included + excluded == 0 then return end
    return T(_("%1 included · %2 excluded"), included, excluded), T(_("✓ %1 · × %2"), included, excluded)
end

function M.statFields()
    return {
        { "hits", _("Hits") },
        { "kudos", _("Kudos") },
        { "comments", _("Comments") },
        { "bookmarks", _("Bookmarks") },
    }
end

function M.stats(filter)
    local parts = {}
    for __, stat in ipairs(M.statFields()) do
        local value = filter[stat[1]]
        if active(value) then parts[#parts + 1] = T(_("%1: %2"), stat[2], value) end
    end
    return summary(parts)
end

return M
