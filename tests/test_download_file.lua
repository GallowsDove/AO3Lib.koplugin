dofile("tests/support/i18n.lua")
local DownloadFile = require("ao3lib.library.download_file")
local destination = os.tmpname()

local function write(path, content)
    local file = assert(io.open(path, "wb"))
    assert(file:write(content))
    assert(file:close())
end

local function read(path)
    local file = io.open(path, "rb")
    if not file then return end
    local content = file:read("*a")
    file:close()
    return content
end

write(destination, "original")
local limited, fallback = DownloadFile.stream(destination .. ".limit", function()
    return { success = false, status = 429, retry_at = 12345 }
end)
assert(limited.retry_at == 12345 and not fallback)
os.remove(destination .. ".limit")
local partial
local ok = pcall(DownloadFile.write, destination, true, nil, nil, function(path)
    partial = path
    write(path, "incomplete")
    error("interrupted")
end)
assert(not ok and partial and not read(partial) and read(destination) == "original")

local function stage(path)
    partial = path
    write(path, "complete")
    return { success = true, missing_images = 2 }
end

local denied = DownloadFile.write(destination, true, function()
    error("state unavailable")
end, nil, stage)
assert(not denied.success and denied.error:find("state unavailable", 1, true))
assert(not read(partial) and read(destination) == "original")

local rename = os.rename
os.rename = function()
    return nil, "rename failed"
end
local failed = DownloadFile.write(destination, true, nil, nil, stage)
os.rename = rename
assert(not failed.success and failed.error:find("rename failed", 1, true))
assert(not read(partial) and read(destination) == "original")

local checks = 0
local worker = assert(DownloadFile.reserveWorker(destination, true, function()
    checks = checks + 1
    return true
end))
local result = DownloadFile.write(destination, true, nil, worker.path, stage)
assert(result.staged == worker.path and checks == 0 and read(destination) == "original")
result = worker.commit(result)
worker.cleanup()
assert(result.success and result.filepath == destination and not result.staged and result.missing_images == 2)
assert(checks == 1 and read(destination) == "complete" and not read(worker.path))
local cancelled = assert(DownloadFile.reserveWorker(destination, true))
write(cancelled.path, "incomplete")
cancelled.cleanup()
assert(not read(cancelled.path) and read(destination) == "complete")
-- Required entries may be visible even when iteration fails later.
local entries, read_error, closes = 0, nil, 0
local Reader = {}
function Reader:new()
    return setmetatable({ entries = { mimetype = {}, ["META-INF/container.xml"] = {} } }, { __index = self })
end
function Reader:open()
    return true
end
function Reader:iterate()
    local i = 0
    return function()
        i = i + 1
        if i <= entries then return i end
        self.err = read_error
    end
end
function Reader:extractToMemory()
    return "application/epub+zip"
end
function Reader:close()
    closes = closes + 1
end
package.loaded["ffi/archiver"] = { Reader = Reader }
local function download(count, err)
    entries, read_error = count, err
    return DownloadFile.write(destination, true, nil, nil, function(path)
        partial = path
        return DownloadFile.stream(path, function(sink)
            assert(sink("PK\003\004archive"))
            return { success = true }
        end)
    end)
end
assert(not download(2, "read error").success and closes == 1)
assert(read(destination) == "complete" and not read(partial))
assert(not download(10001).success and closes == 2)
assert(read(destination) == "complete" and not read(partial))
assert(download(10000).success and closes == 3)
assert(read(destination) == "PK\003\004archive" and not read(partial))
os.remove(destination)
print("PASS: failed writes, pre-commit errors, rename failures, parent commits and cancellation cleanup")
