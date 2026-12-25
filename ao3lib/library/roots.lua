-- Keep configured paths cheap to read on the UI thread. Resolve filesystem
-- aliases only when matching paths from the persistent EPUB index.
local M = {}

function M.configured()
    local download = require("ao3lib.core.config"):readSetting("fanfic_folder_path")
    local home = require("apps/filemanager/filemanagerutil").getHomeFolder()
    local roots = {}
    if type(download) == "string" and download ~= "" then roots[#roots + 1] = download end
    if type(home) == "string" and home ~= "" then roots[#roots + 1] = home end
    -- The organizer needs the actual destination even if only home was set.
    return roots, download
end

function M.signature(roots)
    local parts = {}
    for _, root in ipairs(roots or {}) do
        if type(root) == "string" and root ~= "" then parts[#parts + 1] = #root .. ":" .. root end
    end
    return table.concat(parts, "|")
end

local function clean(root)
    if root:sub(-1) ~= "/" then return root end
    root = root:gsub("/+$", "")
    return root == "" and "/" or root
end

function M.normalize(roots)
    local normalized = {}
    for _, root in ipairs(roots or {}) do
        if type(root) == "string" and root ~= "" then
            normalized[#normalized + 1] = clean(require("ffi/util").realpath(root) or root)
        end
    end
    return normalized
end

function M.contains(roots, path, available)
    if type(path) ~= "string" then return false end
    for _, root in ipairs(roots or {}) do
        if type(root) == "string" and root ~= "" then
            local dir = clean(root)
            local prefix = dir == "/" and "/" or dir .. "/"
            if path:sub(1, #prefix) == prefix and (not available or available(root)) then return true end
        end
    end
    return false
end

return M
