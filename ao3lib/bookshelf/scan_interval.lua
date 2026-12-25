local M = { key = "library_scan_interval_minutes", default = 10, min = 1, max = 1440 }

function M.minutes()
    local value = tonumber(require("ao3lib.core.config"):readSetting(M.key, M.default))
    if not value or value % 1 ~= 0 or value < M.min or value > M.max then return M.default end
    return value
end

return M
