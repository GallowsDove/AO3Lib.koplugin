-- Filter AO3Lib messages without changing KOReader's global log level.
local logger = require("logger")
local M = {}
local levels = { debug = 1, info = 2, warn = 3, error = 4, off = 5 }
local threshold = levels.info

function M.setLevel(level)
    threshold = levels[level] or levels.info
end

function M.isDebug()
    return threshold == levels.debug
end

for method, severity in pairs({ dbg = levels.debug, info = levels.info, warn = levels.warn, err = levels.error }) do
    M[method] = function(...)
        if severity >= threshold and logger[method] then
            return logger[method](...)
        end
    end
end

return M
