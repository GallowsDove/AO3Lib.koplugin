-- Only the first load reads JSON. The original file remains a migration backup.
local buffer = require("string.buffer")
local Fields = require("ao3lib.library.fields")
local logger = require("ao3lib.core.logger")
local M = {}
local VERSION = 1

local function decode(content, legacy)
    if legacy then
        local works, pos, err = require("dkjson").decode(content)
        if err or (pos and content:find("%S", pos)) then return nil, "Invalid JSON history" end
        return works
    end
    local state = buffer.decode(content)
    if type(state) ~= "table" or state.version ~= VERSION then
        return nil, "Unsupported history format"
    end
    return state.works
end

local function normalize(works, legacy)
    if type(works) ~= "table" then return nil, "Invalid history records" end
    local result, count = legacy and {} or works, 0
    for key, work in pairs(works) do
        if type(work) ~= "table" or (type(work.id) ~= "string" and type(work.id) ~= "number")
                or work.id == "" or (work.chapter_data ~= nil and type(work.chapter_data) ~= "table") then
            return nil, "Invalid history record"
        end
        local id = tostring(work.id)
        -- Older JSON files used array positions instead of work IDs.
        if (legacy and result[id]) or (not legacy and key ~= id) then
            return nil, "Duplicate or mismatched history ID"
        end
        work.id = id
        Fields.normalize(work, {"fandoms", "relationships", "characters", "tags"})
        result[id] = work
        count = count + 1
    end
    return result, count
end

function M.read(path, legacy)
    local started = logger.isPerformance() and logger.nowMs()
    local file, err = io.open(path, "rb")
    if not file then return nil, err end
    local content, read_err = file:read("*a")
    file:close()
    if not content then return nil, read_err end
    local read_at = started and logger.nowMs()
    local ok, works, why = pcall(decode, content, legacy)
    if not ok then return nil, "Could not decode history" end
    if why then return nil, why end
    local decoded_at = started and logger.nowMs()
    local history, count = normalize(works, legacy)
    if not history then return nil, count end
    if started then
        local finished = logger.nowMs()
        logger.perf("history load: format=%s bytes=%d works=%d read_ms=%.2f decode_ms=%.2f normalize_ms=%.2f total_ms=%.2f",
            legacy and "json" or "binary", #content, count, read_at-started, decoded_at-read_at,
            finished-decoded_at, finished-started)
    end
    return history
end

local function same(a, b)
    if type(a) ~= "table" then return a == b end
    if type(b) ~= "table" then return false end
    for k, v in pairs(a) do if not same(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end

function M.write(works, destination, temporary, migrating)
    local started = logger.isPerformance() and logger.nowMs()
    local ok, content = pcall(buffer.encode, {version=VERSION, works=works})
    if not ok then return nil, content end
    local file, err = io.open(temporary, "wb")
    if not file then return nil, err end
    local wrote, write_err = file:write(content)
    local closed, close_err = file:close()
    if not wrote or not closed then os.remove(temporary); return nil, write_err or close_err end
    if migrating then
        -- Verify the on-disk round trip before the parent can publish it.
        local restored, why = M.read(temporary, false)
        if not restored or not same(works, restored) then
            os.remove(temporary)
            return nil, why or "History migration verification failed"
        end
    end
    local renamed, rename_err = os.rename(temporary, destination)
    if not renamed then os.remove(temporary); return nil, rename_err end
    if started then
        logger.perf("history write: format=binary bytes=%d migration=%s total_ms=%.2f",
            #content, tostring(migrating), logger.nowMs()-started)
    end
    return true
end

return M
