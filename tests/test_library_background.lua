package.path = "./?.lua;" .. package.path
local H = dofile("tests/support/async.lua")
H.ffi.realpath = function(p)
    return p
end
local function copy(t)
    if type(t) ~= "table" then return t end
    local o = {}
    for k, v in pairs(t) do
        o[k] = copy(v)
    end
    return o
end
local fs, names = {}, {}
for i = 1, 30 do
    names[i] = i .. ".epub"
    fs["/books/" .. names[i]] = { mode = "file", size = 100, modification = 1, change = 1 }
end
fs["/books"] = { mode = "directory" }
local clock, cost = 0, 0
package.loaded["ui/time"] = {
    to_us = function(t)
        return t * 1000
    end,
    monotonic = function()
        return clock
    end,
    ms = function(t)
        return t
    end,
    to_ms = function(t)
        return t
    end,
}
local closed = 0
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(p, key)
        local s = fs[p]
        if not s then return nil, "No such file or directory", 2 end
        return key and s[key] or s
    end,
    symlinkattributes = function(p)
        clock = clock + cost
        return fs[p]
    end,
    dir = function()
        local i = 0
        local handle = {
            close = function()
                closed = closed + 1
            end,
        }
        return function()
            i = i + 1
            if names[i] then return names[i] end
            handle:close()
        end,
            handle
    end,
}
local cache, flushes = {}, 0
package.loaded.luasettings = {
    open = function()
        return {
            readSetting = function(_, _, default)
                return cache
            end,
            saveSetting = function(_, _, v)
                assert(not H.inChild())
                cache = v
            end,
            flush = function()
                assert(not H.inChild(), "Worker flushed the metadata cache")
                flushes = flushes + 1
            end,
        }
    end,
}
package.loaded.datastorage = {
    getDataDir = function()
        return "/data"
    end,
}
package.loaded.util = {
    tableDeepCopy = copy,
    trim = function(s)
        return s:match("^%s*(.-)%s*$")
    end,
    unicodeCodepointToUtf8 = string.char,
}
package.loaded["ao3lib.library.history"] = {
    rememberLocal = function()
        error("Read-only discovery wrote history")
    end,
    save = function()
        error("Read-only discovery saved history")
    end,
}
local Reader = {}
function Reader:new()
    return setmetatable({}, { __index = self })
end
function Reader:open(path)
    assert(H.inChild(), "Uncached EPUB opened in UI process")
    H.sleep(2)
    local id = path:match("/(%d+)%.epub$")
    self.bytes = {
        ["META-INF/container.xml"] = '<container><rootfile full-path="content.opf"/></container>',
        ["content.opf"] = "<package><dc:title>Work "
            .. id
            .. '</dc:title><dc:creator>Writer</dc:creator><manifest><item id="p" href="preface.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="p"/></spine></package>',
        ["preface.xhtml"] = '<div id="preface"><p class="message"><a href="https://archiveofourown.org/works/'
            .. id
            .. '">Original</a></p><dl><dt>Series:</dt><dd>Part 2 of <a href="/series/42">Shared series</a></dd></dl></div>',
    }
    self.entries = {}
    for p, s in pairs(self.bytes) do
        local e = { path = p, size = #s, mode = "file" }
        self.entries[p] = e
        self.entries[#self.entries + 1] = e
    end
    return true
end
function Reader:iterate()
    local i = 0
    return function()
        i = i + 1
        return self.entries[i]
    end
end
function Reader:extractToMemory(p)
    return self.bytes[p]
end
function Reader:close() end
package.loaded["ffi/archiver"] = { Reader = Reader }
local Epub = require("ao3lib.library.epub")
local Library = require("ao3lib.library.discovery")
local final, progress, error
local partials = {}
Library.scan(
    { "/books" },
    function(works, err)
        final = works
        error = err
    end,
    nil,
    {
        read_only = true,
        progress = function(works)
            local n = 0
            for _ in pairs(works) do
                n = n + 1
            end
            partials[#partials + 1] = n
        end,
    }
)
H.tick() -- directory walk starts its first worker and returns immediately
assert(not final and H.forks == 1)
fs["/books/1.epub"].size = 200 -- reject the old worker fingerprint
H.drain()
assert(final and not error and not final["1"])
local n = 0
for _ in pairs(final) do
    n = n + 1
end
assert(n == 29 and H.forks == 2)
local incremental = false
for _, count in ipairs(partials) do
    if count > 0 and count < 29 then incremental = true end
end
assert(incremental, "Discovery did not publish intermediate results")
local before = H.forks
Library.scan({ "/books" }, function(works)
    final = works
end, nil, { read_only = true })
H.drain()
assert(final["1"] and H.forks == before + 1, "Only the changed/unaccepted EPUB should be parsed again")
-- Reuse regular file attributes, but follow symlinks to validate the target.
local lfs = package.loaded["libs/libkoreader-lfs"]
local attributes, symlinkattributes = lfs.attributes, lfs.symlinkattributes
local lookups = {}
lfs.attributes = function(path, key)
    if path:match("%.epub$") then lookups[#lookups + 1] = path end
    return attributes(path, key)
end
lfs.symlinkattributes = function(path)
    if path == "/books/2.epub" then return { mode = "link" } end
    return symlinkattributes(path)
end
local timing, epub_timing
local logger = require("ao3lib.core.logger")
package.loaded.logger.dbg = function(line)
    timing = line
    if line:find("AO3 PERF epub:", 1, true) then epub_timing = line end
end
logger.setLevel("debug")
before = H.forks
Library.scan({ "/books" }, function(works)
    final = works
end, nil, { read_only = true })
H.drain()
assert(H.forks == before, "Warm scans must not spawn an EPUB parser")
assert(final["2"] and #lookups == 1 and lookups[1] == "/books/2.epub")
assert(timing:find("batches=1 epubs=30 queued=0"), "Fast cached entries should share one batch")
assert(timing:find("walk=0ms worker_wait=0ms"))
assert(not epub_timing)
logger.setLevel("performance")
Library.scan({ "/books" }, function(works)
    final = works
end, nil, { read_only = true })
clock = clock + 18
H.drain()
assert(epub_timing:find("scope=discovery checks=30 stats=1", 1, true), epub_timing)
assert(timing:find("AO3 PERF discovery:", 1, true) and timing:find("scheduled_wait_ms=18 max_wait_ms=18", 1, true))
logger.setLevel("info")
lfs.attributes, lfs.symlinkattributes = attributes, symlinkattributes
-- The time budget also applies with DEBUG timing disabled.
clock = 0
cost = 5
final = nil
local partial
Library.scan(
    { "/books" },
    function(works)
        final = works
    end,
    nil,
    {
        read_only = true,
        progress = function(works)
            partial = works
        end,
    }
)
H.tick()
assert(not final and partial["5"] and not partial["6"] and clock == 25, "Yield after 25 ms of directory work")
H.drain()
assert(final["30"] and H.forks == before, "Resume without skipping cached EPUBs")
cost = 0
-- Cancellation during a batch cannot import results into the parent cache.
for _, s in pairs(fs) do
    if s.mode == "file" then s.modification = 2 end
end
local completed = false
local scan = Library.scan({ "/books" }, function()
    completed = true
end, nil, { read_only = true })
H.tick()
scan.cancel()
H.drain()
assert(not completed)
local _, known = Epub.cached("/books/2.epub")
assert(not known)
-- Worker startup failure reports a retryable scan failure, not a negative cache.
H.fail_fork = true
Library.scan({ "/books" }, function(_, err)
    error = err
end, nil, { read_only = true })
H.drain()
H.fail_fork = false
assert(error and error:find("Could not start", 1, true))
_, known = Epub.cached("/books/2.epub")
assert(not known)
assert(closed > 0)
-- Loading the shared library snapshot must use a real worker and keep
-- differently rooted libraries isolated.
for _, s in pairs(fs) do
    if s.mode == "file" then s.modification = 1 end
end
local LocalCache = require("ao3lib.library.local_cache")
-- Shelf discovery shares only nested fields. A subsequent mutable screen
-- must not be able to edit the shelf snapshot or the persistent EPUB cache.
logger.setLevel("performance")
Library.scan({ "/books" }, function(works)
    final = works
end, nil, { read_only = true, borrow_metadata = true })
H.drain()
assert(epub_timing:find("copies=0 ", 1, true) and epub_timing:find("views=30 ", 1, true), epub_timing)
logger.setLevel("info")
local path = "/books/2.epub"
local view = Epub.read(path, nil, true)
assert(view ~= final["2"] and view.series == final["2"].series)
view.title = "Changed"
assert(Epub.cached(path).title ~= "Changed")
local mutable = LocalCache.get({ "/books" })
mutable["2"].series[1].id = 0
assert(final["2"].series[1].id == 42 and Epub.cached(path).series[1].id == 42)
assert(LocalCache.get({ "/books" })["2"] == mutable["2"], "Detach only once per shared snapshot")
local independent = Epub.read(path)
independent.authors[1] = "Changed"
assert(Epub.cached(path).authors[1] == "Writer")
local seeded
LocalCache.load({ "/books" }, function(found)
    seeded = found
end)
H.drain()
assert(seeded and seeded["1"] and LocalCache.get({ "/books" })["1"])
assert(not LocalCache.get({ "/other" }), "A different library must not reuse the snapshot")
fs["/books/31.epub"] = { mode = "file", size = 100, modification = 1, change = 1 }
local changes = 0
package.loaded["ao3lib.bookshelf.sources"] = {
    libraryChanged = function()
        changes = changes + 1
    end,
}
LocalCache.index("/books/31.epub")
H.drain()
assert(changes == 1)
assert(
    LocalCache.get({ "/books" })["31"] and Epub.cached("/books/31.epub"),
    "A successful download must enter the shared and persistent EPUB indexes"
)
-- Old persistent metadata must seed validation and gain series automatically.
cache["/books/2.epub"].metadata_version = 3
cache["/books/2.epub"].work.series = nil
LocalCache.load({ "/books" }, function(found)
    seeded = found
end)
H.drain()
assert(
    seeded["2"].series[1].id == 42 and seeded["2"].series[1].position == "2",
    "Opening the library must refresh old metadata without a manual directory rescan"
)
fs["/books/1.epub"] = nil
LocalCache.load({ "/books" }, function(found)
    seeded = found
end)
H.drain()
assert(
    not seeded["1"] and not LocalCache.get({ "/books" })["1"],
    "A file deleted outside AO3Lib must be removed during validation"
)
fs["/books"] = nil
fs["/books/2.epub"] = nil
LocalCache.load({ "/books" }, function(found)
    seeded = found
end)
H.drain()
assert(seeded["2"], "An unavailable library root must not erase indexed works")
local scan_error
Library.scan({ "/books" }, function(_, err)
    scan_error = err
end, nil, { read_only = true })
H.drain()
assert(
    scan_error and LocalCache.get({ "/books" })["2"],
    "A rescan of inaccessible storage must fail without replacing the index"
)
LocalCache.removePath("/books/31.epub")
assert(changes == 2)
assert(
    not LocalCache.get({ "/books" })["31"] and not Epub.cached("/books/31.epub"),
    "An AO3Lib deletion must remove both indexes immediately"
)
print(
    "PASS: real batched EPUB workers; progressive discovery; parent-only cache writes; warm cache fast path; changed-file rejection; cancellation; worker failure without negative caching"
)
