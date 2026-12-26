package.path = "./?.lua;" .. package.path
local now, domain = 1000, "https://archiveofourown.org"
os.time = function()
    return now
end
package.loaded["ao3lib.core.config"] = {
    readSetting = function()
        return domain
    end,
}
package.loaded["ui/network/manager"] = {
    isConnected = function()
        return true
    end,
}
package.loaded["ao3lib.ao3.background"] = {
    available = function()
        return true
    end,
}
local jobs = {}
package.loaded["ao3lib.ao3.highlight_refresh"] = {
    queue = function(key, current, complete)
        assert(not jobs[key])
        jobs[key] = { current = current, complete = complete }
    end,
}
local favorites = require("ao3lib.ao3.favorite_cache")
local mutes = require("ao3lib.ao3.mute_cache")
local owner, notices = {}, 0
mutes.watch(owner, function()
    notices = notices + 1
end)
mutes.ensure()
favorites.ensure()
assert(jobs.mutes and jobs.favorites and mutes.pending())
jobs.mutes.complete(nil)
jobs.mutes = nil
assert(not mutes.pending() and notices == 1, "A failed first refresh must release waiting views")
jobs.favorites.complete({ success = true, username = "Me", tags = { { name = "New Tag" } } })
jobs.favorites = nil
now = 1059
mutes.ensure()
assert(not jobs.mutes)
now = 1060
mutes.ensure()
assert(jobs.mutes)
jobs.mutes.complete({
    success = true,
    username = "Me",
    domain = domain,
    fetched_at = now,
    users = { { name = "New Tag", id = "13" } },
})
jobs.mutes = nil
now = 1299
favorites.ensure()
assert(not jobs.favorites)
now = 1300
favorites.ensure()
assert(jobs.favorites)
favorites.set("New Tag", false)
assert(not jobs.favorites.current())
jobs.favorites.complete({ success = true, username = "Me", tags = { { name = "New Tag" } } })
assert(not favorites.contains("New Tag") and mutes.contains("new tag"))
assert(mutes.match({ author_accounts = { "NEW TAG" } })[1] == "New Tag")
assert(mutes.snapshot().users[1].id == "13")
now = 1360
assert(not mutes.snapshot(), "Reading a cached ID must not extend its lifetime")
mutes.ensure()
assert(jobs.mutes)
domain = "https://other.example"
jobs.mutes.complete({ success = true, username = "Me", users = { { name = "Another" } } })
assert(not mutes.contains("Another") and not mutes.contains("New Tag"))
print("PASS: independent account caches, expiry, retry delay and stale refresh rejection")
