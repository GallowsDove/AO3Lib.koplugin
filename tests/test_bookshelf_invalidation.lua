local H = dofile("tests/support/network.lua")
package.loaded["apps/filemanager/filemanagerutil"].getHomeFolder = function()
    return "/books"
end
local scheduled, builds = H.tasks, 0
package.loaded["ao3lib.ao3.background"] = {
    available = function()
        return true
    end,
}
package.loaded["ao3lib.library.discovery"] = {
    scan = function(_, done)
        done({})
    end,
}
package.loaded["ao3lib.bookshelf.source_cache"] = {
    new = function()
        return {
            clear = function() end,
            groups = function()
                builds = builds + 1
            end,
        }
    end,
}
package.loaded["lib/bookshelf_sources"] = {
    API = 1,
    register = function()
        return true
    end,
    changed = function() end,
    revision = function()
        return 0
    end,
}
local function invalidate() end
local function repository()
    return {
        getBySource = function()
            return {}
        end,
        invalidateBookCache = invalidate,
        invalidateFavoritesCache = invalidate,
        forgetBook = invalidate,
    }
end

local repo = repository()
local emit
repo.onCacheInvalidation = function(owner, callback)
    assert(not emit, "Duplicate listener")
    emit = function(event)
        callback(owner, event)
    end
end
repo.onDataGeneration = function()
    error("Use only the cache listener when available")
end
local sources = dofile("ao3lib/bookshelf/sources.lua")
assert(sources.install(repo) and sources.install(repo))
assert(
    repo.invalidateBookCache == invalidate
        and repo.invalidateFavoritesCache == invalidate
        and repo.forgetBook == invalidate
)
assert(builds == 1 and #scheduled == 0)
emit({ kind = "invalidateBookCache", reason = "ao3-source" })
assert(#scheduled == 0)
emit({ kind = "invalidateProgressCache", filepath = "/one.epub" })
emit({ kind = "invalidateProgressCache", filepath = "/two.epub" })
emit({ kind = "invalidateFavoritesCache" })
assert(#scheduled == 1 and builds == 1, "A burst should queue one deferred rebuild")
table.remove(scheduled, 1)()
assert(builds == 2)
emit({ kind = "walkChanged" })
table.remove(scheduled, 1)()
assert(builds == 3)

local legacy = repository()
local generation
legacy.onDataGeneration = function(owner, callback)
    generation = function()
        callback(owner)
    end
end
legacy.forgetBook = function(path)
    return path, nil, true
end
assert(dofile("ao3lib/bookshelf/sources.lua").install(legacy))
legacy.invalidateBookCache("ao3-source")
assert(#scheduled == 0)
local path, middle, last = legacy.forgetBook("/one.epub")
assert(path == "/one.epub" and middle == nil and last == true and #scheduled == 1)
generation()
legacy.invalidateFavoritesCache()
assert(#scheduled == 1 and builds == 4)
table.remove(scheduled, 1)()
assert(builds == 5)
print("PASS: Bookshelf cache listener, deferred bursts and legacy invalidators")
