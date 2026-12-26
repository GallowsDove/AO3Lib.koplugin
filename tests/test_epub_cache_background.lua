package.path = "./?.lua;" .. package.path
local H = dofile("tests/support/async.lua")
function H.UI:unschedule(fn)
    for i = #H.jobs, 1, -1 do
        if H.jobs[i] == fn then table.remove(H.jobs, i) end
    end
end
local root = os.tmpname()
os.remove(root)
assert(os.execute("mkdir " .. root) == 0)
assert(os.execute("mkdir " .. root .. "/cache") == 0)
local filename = root .. "/cache/ao3_epubs.bin"
local legacy = root .. "/cache/ao3_epubs.lua"
local loads = 0
local persistent = {}
package.loaded.luasettings = {
    open = function(_, path)
        assert(path == legacy)
        loads = loads + 1
        return {
            readSetting = function(_, key)
                assert(key == "preface_v1")
                return persistent
            end,
        }
    end,
}
package.loaded.datastorage = {
    getDataDir = function()
        return root
    end,
}
local stats = {
    ["/books/1.epub"] = { mode = "file", size = 1, modification = 1, change = 1 },
    ["/books/2.epub"] = { mode = "file", size = 2, modification = 2, change = 2 },
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, key)
        local item = stats[path]
        return key and item and item[key] or item
    end,
}
package.loaded.util = {
    trim = function(s)
        return s:match("^%s*(.-)%s*$")
    end,
    tableDeepCopy = function(t)
        local out = {}
        for k, v in pairs(t) do
            out[k] = v
        end
        return out
    end,
}
-- Check that normal cache serialization never occurs on the UI thread.
local allow_parent = false
local store = require("ao3lib.library.epub_store")
local write = store.write
function store.write(...)
    assert(H.inChild() or allow_parent, "Scheduled cache serialization blocked the UI")
    if H.inChild() then H.sleep(50) end
    return write(...)
end
local Epub = require("ao3lib.library.epub")
local log = require("ao3lib.core.logger")
assert(not Epub.profile("disabled"))
local lines, clock = {}, 0
package.loaded.logger.dbg = function(line)
    lines[#lines + 1] = line
end
package.loaded["ui/time"] = {
    monotonic = function()
        clock = clock + 1000
        return clock
    end,
    to_us = function(t)
        return t
    end,
}
log.setLevel("performance")
local report = Epub.profile("test")
local function accept(path, id)
    local stat = stats[path]
    assert(Epub.accept({
        path = path,
        size = stat.size,
        mtime = stat.modification,
        change = stat.change,
        metadata_version = 4,
        work = { id = id, title = "Work", summary = "Summary " .. id },
    }))
end
accept("/books/1.epub", "1")
assert(Epub.isCurrent("/books/1.epub"))
stats["/books/1.epub"].change = 3
assert(not Epub.isCurrent("/books/1.epub"))
stats["/books/1.epub"].change = 1
report()
assert(lines[1]:find("AO3 PERF epub load: ok=true bytes=0 works=0 other=0", 1, true))
assert(lines[2]:find("scope=test checks=3 stats=3 validation_ms=3.00 copies=1 copy_ms=1.00", 1, true))
H.tick() -- start first serialization worker
assert(H.forks == 1 and not io.open(filename, "r"))
accept("/books/2.epub", "2") -- supersede the in-flight snapshot
H.drain()
local saved = store.read(filename)
assert(
    saved["/books/1.epub"] and saved["/books/2.epub"] and H.forks == 2,
    "A changed cache must discard stale output and publish a fresh snapshot"
)
-- A synchronous checkpoint supersedes any already-running worker.
local summaries = Epub.cachedSummaries()
Epub.invalidate("/books/1.epub", true)
H.tick()
assert(summaries["/books/1.epub"] == "Summary 1" and not Epub.cachedSummaries()["/books/1.epub"])
accept("/books/1.epub", "1")
allow_parent = true
Epub.flush()
allow_parent = false
H.drain()
local output = table.concat(lines, "\n")
assert(output:find("AO3 PERF epub checkpoint: ok=true", 1, true))
assert(output:find("AO3 PERF background: pid=%d+ bytes=%d+ spawn_ms="))
assert(output:find("task_ms=[%d.]+ post_task_ms=[%d.]+"))
saved = store.read(filename)
assert(saved["/books/1.epub"] and saved["/books/2.epub"], "Stale worker overwrote an explicit checkpoint")
assert(loads == 1, "Warm binary loads read the legacy cache")
saved["/books/other.epub"] = { size = 4, mtime = 1, change = 2, work = false }
persistent = saved
local function reload()
    package.loaded["ao3lib.library.epub"] = nil
    Epub = require("ao3lib.library.epub")
    assert(Epub.isCurrent("/books/1.epub"))
    H.drain()
end
assert(os.remove(filename))
reload()
assert(loads == 2 and store.read(filename)["/books/other.epub"].work == false)
local forks = H.forks
reload()
assert(loads == 2 and H.forks == forks, "Warm start should skip migration")
-- Upgrade only the unmarked work in a mixed binary cache, without rescanning.
local old = store.read(filename)
old["/books/1.epub"].work = {
    id = "1",
    title = "Work",
    author = " Alice, Bob, Alice ",
    category = " Gen, F/F ",
    rating = " Mature ",
    tags = { " A, B ", "A, B", "", "C" },
}
local file = assert(io.open(filename, "wb"))
file:write(require("string.buffer").encode({ version = 1, entries = old }))
file:close()
reload()
assert(loads == 2 and H.forks == forks + 1)
local restored, format, normalized = store.read(filename)
assert(format == "binary" and normalized == 0 and restored["/books/other.epub"].work == false)
local work = assert(Epub.cached("/books/1.epub"))
local metadata = require("ao3lib.bookshelf.metadata")
local fields = metadata.fromWork(work)
assert(fields.ao3_tags == work.tags and fields.ao3_authors == work.authors)
assert(table.concat(fields.ao3_tags, "|") == "A, B|C" and table.concat(fields.ao3_authors, "|") == "Alice|Bob")
assert(fields.ao3_ratings[1] == "Mature" and fields.ao3_categories[2] == "F/F")
local fallback = metadata.fromWork(old["/books/1.epub"].work)
assert(table.concat(fallback.ao3_tags, "|") == "A, B|C" and fallback.ao3_authors[2] == "Bob")
reload()
assert(H.forks == forks + 1 and loads == 2, "Normalized cache must stay warm")
for _, bytes in ipairs({
    "broken",
    require("string.buffer").encode({ version = 99, entries = {} }),
    require("string.buffer").encode({ version = 1, entries = { bad = true } }),
}) do
    local file = assert(io.open(filename, "wb"))
    file:write(bytes)
    file:close()
    reload()
    local restored, format = store.read(filename)
    assert(format == "binary" and restored["/books/1.epub"].work.id == "1")
end
assert(loads == 5)
-- Failed checkpoints must leave the last published binary intact and retryable.
local original = store.write
store.write = function()
    error("simulated write failure")
end
Epub.invalidate("/books/1.epub")
assert(Epub.metrics().dirty and store.read(filename)["/books/1.epub"])
store.write = original
allow_parent = true
Epub.flush()
assert(not Epub.metrics().dirty and not store.read(filename)["/books/1.epub"])
assert(os.remove(filename))
assert(os.execute("rmdir " .. root .. "/cache " .. root) == 0, "Temporary cache files leaked")
print("PASS: binary EPUB migration, recovery, stale snapshot protection, explicit checkpoint and cleanup")
