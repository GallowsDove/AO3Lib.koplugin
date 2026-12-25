-- A slow directory scan must not prevent cached EPUBs warming saved shelves.
package.path = "./?.lua;" .. package.path
local H = dofile("tests/support/async.lua")
package.loaded.gettext = function(s)
    return s
end
package.loaded["ao3lib.core.config"] = {
    readSetting = function()
        return "/books"
    end,
}
package.loaded["apps/filemanager/filemanagerutil"] = {
    getHomeFolder = function()
        return "/books"
    end,
}
package.loaded["ao3lib.library.history"] = {
    revision = function()
        return 0
    end,
}
local books = {
    ["/books/one.epub"] = { id = "1", title = "One", authors = { "Author" }, fandoms = { "Fandom" } },
    ["/books/two.epub"] = { id = "2", title = "Two", authors = { "Author" }, fandoms = { "Fandom" } },
}
package.loaded["ao3lib.library.epub"] = {
    candidatePaths = function(roots)
        assert(H.inChild() and roots[1] == "/books")
        return { "/books/one.epub", "/books/stale.epub" }
    end,
    cached = function(path)
        assert(H.inChild())
        return books[path]
    end,
    read = function()
        error("Bootstrap must only use validated cache entries")
    end,
}
local finish_scan
package.loaded["ao3lib.library.discovery"] = {
    scan = function(_, done)
        finish_scan = done
    end,
}
local specs = {}
local Sources = {
    API = 1,
    register = function(id, spec)
        specs[id] = spec
        return true
    end,
    changed = function() end,
    list = function(id)
        return specs[id].list()
    end,
}
package.loaded["lib/bookshelf_sources"] = Sources
local sort = { { key = "book_count", reverse = true } }
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(key, default)
        if key == "tabs" then return { { source = { kind = "ao3_fandoms" }, filter = {}, sort_priority = sort } } end
        return default
    end,
}
package.loaded["lib/bookshelf_sort_engine"] = {
    chainedComparator = function()
        return function(a, b)
            return a.book_count > b.book_count
        end
    end,
}
local Repo = {
    getBySource = function(source)
        return Sources.list(source.kind)
    end,
    lightMetaFor = function()
        return {}
    end,
}
local Extension = require("ao3lib.bookshelf.sources")
assert(Extension.install(Repo) and finish_scan, "Startup must start discovery")
H.drain()
local page, total = Repo.getBySource({ kind = "ao3_fandoms" }, {}, sort, 0, 10)
assert(total == 1 and page[1].book_count == 1, "A warm cached shelf must be available while discovery is still running")
package.loaded["ao3lib.library.epub"].read = function(path)
    assert(H.inChild())
    return books[path]
end
finish_scan({ one = { path = "/books/one.epub" }, two = { path = "/books/two.epub" } })
H.drain()
page, total = Repo.getBySource({ kind = "ao3_fandoms" }, {}, sort, 0, 10)
assert(total == 1 and page[1].book_count == 2, "Completed discovery must replace the bootstrap with the full library")
print("PASS: cached AO3 shelves become available during slow discovery and refresh afterward")

-- Reproduce the PocketBook startup order: native metadata settles while
-- discovery is running, then the scan confirms the already published paths.
local Epub = require("ao3lib.library.epub")
local version = 0
Epub.revision = function()
    return version
end
Epub.candidatePaths = function()
    return { "/books/one.epub", "/books/two.epub" }
end
local function startup(change)
    package.loaded["ao3lib.bookshelf.sources"] = nil
    local generation, epoch, ready = 0, 0
    local repo = {
        getBySource = function(source)
            return Sources.list(source.kind)
        end,
        lightMetaFor = function()
            return {}
        end,
        cacheEpoch = function()
            return epoch
        end,
        dataGeneration = function()
            return generation
        end,
        onDataGeneration = function(_, fn)
            ready = fn
        end,
    }
    local before = H.forks
    assert(require("ao3lib.bookshelf.sources").install(repo))
    H.drain()
    assert(H.forks == before, "Generation zero should not build a disposable catalog")
    if change ~= "no event" then
        generation, epoch = 1, 3
        ready()
        ready()
        H.drain()
        assert(H.forks == before + 1)
        local preview = repo.getBySource({ kind = "ao3_fandoms" }, {}, sort, 0, 10)
        assert(preview[1].book_count == 2)
    end
    local found = { { path = "/books/two.epub" }, { path = "/books/one.epub" } }
    if change == "metadata" then
        books["/books/one.epub"].title = "New title"
        version = version + 1
    elseif change == "replacement" then
        books["/books/new.epub"] = books["/books/one.epub"]
        found[2].path = "/books/new.epub"
    end
    finish_scan(found)
    H.drain()
    local results = repo.getBySource({ kind = "ao3_fandoms" }, {}, sort, 0, 10)
    assert(results[1].book_count == 2)
    local expected = (change == "metadata" or change == "replacement") and 2 or 1
    assert(H.forks == before + expected, "Unexpected number of startup workers: " .. tostring(change))
end
startup()
startup("no event")
startup("metadata")
startup("replacement")
print("PASS: startup reuses matching shelves and refreshes changed paths or metadata")
