-- Canonical AO3 names are also used in search requests. Keep them untranslated.
local M = {}

M.options = {
    Rating = {
        { id = "9", name = "Not Rated" },
        { id = "10", name = "General Audiences" },
        { id = "11", name = "Teen and Up Audiences" },
        { id = "12", name = "Mature" },
        { id = "13", name = "Explicit" },
    },
    Category = {
        { id = "116", name = "F/F" },
        { id = "22", name = "F/M" },
        { id = "21", name = "Gen" },
        { id = "23", name = "M/M" },
        { id = "2246", name = "Multi" },
        { id = "24", name = "Other" },
    },
    Warning = {
        { id = "14", name = "Creator Chose Not To Use Archive Warnings" },
        { id = "17", name = "Graphic Depictions Of Violence" },
        { id = "18", name = "Major Character Death" },
        { id = "16", name = "No Archive Warnings Apply" },
        { id = "19", name = "Rape/Non-Con" },
        { id = "20", name = "Underage Sex" },
    },
}

function M.name(kind, id)
    id = tostring(id)
    for _, option in ipairs(M.options[kind]) do
        if option.id == id then return option.name end
    end
end

function M.normalizedName(value)
    local name = tostring(value or ""):gsub("%s+", " "):match("^%s*(.-)%s*$"):lower()
    if name == "creator choose not to use archive warnings" then name = "creator chose not to use archive warnings" end
    return name
end

-- Compare normalized names, but keep the first spelling and order for AO3.
function M.mergeNames(first, second)
    local names, seen = {}, {}
    local function append(values)
        for _, value in ipairs(values or {}) do
            if type(value) == "string" then
                local key = M.normalizedName(value)
                if key ~= "" and not seen[key] then
                    seen[key] = true
                    names[#names + 1] = value
                end
            end
        end
    end
    append(first)
    append(second)
    return names
end

return M
