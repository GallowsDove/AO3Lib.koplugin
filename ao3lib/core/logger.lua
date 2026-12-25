-- Filter AO3Lib messages without changing KOReader's global log level.
local logger = require("logger")
local M = {}
local levels = { performance = 0, debug = 1, info = 2, warn = 3, error = 4, off = 5 }
local threshold = levels.info

function M.setLevel(level)
    threshold = levels[level] or levels.info
end

function M.isDebug()
    return threshold <= levels.debug
end

function M.isPerformance()
    return threshold == levels.performance
end

-- Keep sub-millisecond precision when accumulating many short lookups.
local time
function M.nowMs()
    time = time or require("ui/time")
    return time.to_us(time.monotonic()) / 1000
end

function M.perf(format, ...)
    if M.isPerformance() and logger.dbg then
        logger.dbg("AO3 PERF " .. string.format(format, ...))
    end
end

for method, severity in pairs({ dbg = levels.debug, info = levels.info, warn = levels.warn, err = levels.error }) do
    M[method] = function(...)
        if severity >= threshold and logger[method] then
            return logger[method](...)
        end
    end
end

return M
