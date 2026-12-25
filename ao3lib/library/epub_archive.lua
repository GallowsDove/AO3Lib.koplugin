-- Share archive lifetime and iteration limits while callers inspect different entries.
local M = {}
local MAX_ENTRIES = 10000

-- A nil result without an error is a completed scan with no usable work.
-- Read failures must remain distinguishable so the library can retry them.
function M.read(path, inspect)
    local reader
    local ok, result = pcall(function()
        reader = require("ffi/archiver").Reader:new()
        if not reader:open(path) then error("Could not open EPUB archive") end
        local count = 0
        for _ in reader:iterate() do
            count = count + 1
            if count > MAX_ENTRIES then return nil end
        end
        if reader.err then error(reader.err) end
        local value = inspect(reader)
        if reader.err then error(reader.err) end
        return value
    end)
    if reader then
        local closed, err = pcall(reader.close, reader)
        if ok and not closed then return nil, tostring(err) end
    end
    if not ok then return nil, tostring(result) end
    return result
end

return M
