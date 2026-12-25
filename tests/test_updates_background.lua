package.path = "./?.lua;" .. package.path
dofile("tests/support/updates.lua")
local H = dofile("tests/support/async.lua")
package.loaded["ao3lib.ao3.background"] = nil
local B = require("ao3lib.ao3.background")
local Updates = require("ao3lib.updates.checks")
local path = "/books/worker.epub"
local work =
    { id = "worker", path = path, title = "Worker", chapters = "1/2", chapter_data = { { id = "first", read = true } } }
local fs = require("libs/libkoreader-lfs")
local attr = fs.attributes
fs.attributes = function(p)
    if p == path then return { mode = "file", size = 100, modification = 1, change = 1 } end
    return attr(p)
end
fs.symlinkattributes = fs.attributes
local Epub = require("ao3lib.library.epub")
local read = Epub.read
Epub.read = function(p)
    if p == path then return work end
    return read(p)
end
local Client = require("ao3lib.ao3.client")
Client.getWorkMetadata = function()
    local result, err = B.await(function()
        H.sleep(80)
        return {
            id = "worker",
            chapters = "2/2",
            chapterData = { { id = "first" }, { id = "second" } },
            epub_link = "https://example.test/work.epub",
        }
    end)
    return result and { success = true, work_metadata = result } or { success = false, error = err }
end
local owner = { item_table = {} }
H.UI:show(owner)
local session = Updates.new({ work })
local entry = session.entries[1]
session:run("check", { entry })
H.tick()
H.tick()
assert(H.forks == 1 and session.busy)
assert(#H.stack == 1 and H.stack[1] == owner, "Review checks must not show request popups")
session:stop()
H.drain()
assert(entry.status == "unchecked" and session.done == 0)
session:run("check", { entry })
H.tick()
H.tick()
owner.item_table = {} -- A review refresh must not cancel its own network request.
H.UI:close(owner) -- Checks continue silently after leaving review.
H.drain()
assert(#H.stack == 0, "Detached checks must not show request popups")
H.UI:show(owner)
assert(entry.status == "update" and session.done == 1)
local commits = 0
Client.downloadEpub = function(_, _, _, _, before_commit)
    B.await(function()
        H.sleep(100)
        return { success = true }
    end)
    assert(before_commit())
    commits = commits + 1
    return { success = true, filepath = path }
end
session:run("update", { entry })
H.tick()
H.tick()
assert(#H.stack == 1 and H.stack[1] == owner, "Review downloads must not show request popups")
session.closed = true
H.drain()
assert(commits == 0 and entry.status == "update", "Closing the review must discard an in-flight update before commit")
assert(#H.warnings == 0)
print(
    "PASS: Stop interrupts in-flight update checks; resume works; closing review cancels a pending download before its commit or reading-state writes"
)
