local Archive = require("ao3lib.library.epub_archive")
local Reader = {}
local closes = 0

function Reader:new()
    return setmetatable({}, { __index = self })
end
function Reader:open(path)
    self.path = path
    return path ~= "missing"
end
function Reader:iterate()
    return function()
        if self.path == "broken" then self.err = "iteration failed" end
    end
end
function Reader:close()
    closes = closes + 1
end
package.loaded["ffi/archiver"] = { Reader = Reader }

local function inspect(reader)
    if reader.path == "ordinary" then return nil end
    if reader.path == "exception" then error("invalid metadata") end
    if reader.path == "truncated" then reader.err = "extraction failed" end
    return "metadata"
end

local work, err = Archive.read("ordinary", inspect)
assert(not work and not err and closes == 1)
for _, path in ipairs({ "missing", "broken", "exception", "truncated" }) do
    local before = closes
    work, err = Archive.read(path, inspect)
    assert(not work and err and closes == before + 1, path)
end
work, err = Archive.read("valid", inspect)
assert(work == "metadata" and not err and closes == 6)
print("PASS: archive cleanup and distinction between ordinary EPUBs and failed reads")
