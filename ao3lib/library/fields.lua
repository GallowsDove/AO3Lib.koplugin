-- Legacy display fields may be comma-separated strings. Stored metadata must
-- keep a single string intact because AO3 tag names can themselves contain commas.
local M = {}

function M.list(value, split_commas)
    if type(value) == "table" then return value end
    if type(value) ~= "string" then return {} end
    if not split_commas then return { value } end
    local result = {}
    for item in value:gmatch("([^,]+)") do
        result[#result + 1] = require("util").trim(item)
    end
    return result
end

function M.normalize(work, fields, split_commas)
    for __, field in ipairs(fields) do
        work[field] = M.list(work[field], split_commas)
    end
    return work
end

function M.cleanList(value, split)
    local out, seen = {}, {}
    if type(value) == "string" then
        if split then
            local parts = {}
            for part in value:gmatch("[^,\n]+") do
                parts[#parts + 1] = part
            end
            value = parts
        else
            value = { value }
        end
    end
    for _, item in ipairs(type(value) == "table" and value or {}) do
        if type(item) == "string" then
            item = item:match("^%s*(.-)%s*$")
            if item ~= "" and not seen[item] then
                seen[item] = true
                out[#out + 1] = item
            end
        end
    end
    return out
end

local epub_lists = { "authors", "categories", "warnings", "fandoms", "relationships", "characters", "tags" }

-- Keep display strings and missing fields intact. Only legacy author/category
-- strings can be split safely; commas are significant in individual AO3 tags.
function M.normalizeEpub(work)
    if work._ao3_lists_normalized then return false end
    for _, key in ipairs(epub_lists) do
        local value = work[key]
        if key == "authors" then value = value or work.author end
        if key == "categories" then value = value or work.category end
        if value then work[key] = M.cleanList(value, key == "authors" or key == "categories") end
    end
    -- Rating remains a scalar for the reader and library.
    if type(work.rating) == "string" then
        work.rating = work.rating:match("^%s*(.-)%s*$")
    elseif work.rating then
        work.rating = M.cleanList(work.rating)
    end
    work._ao3_lists_normalized = true
    return true
end

return M
