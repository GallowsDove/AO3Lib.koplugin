-- Reuse failure/EPUB validation fixtures, then enable real subprocesses.
package.path = "./?.lua;" .. package.path
local env = dofile("tests/support/client.lua")
env.installArchive()
package.loaded["ao3lib.library.html_epub"] = {}
local H = dofile("tests/support/async.lua")
package.loaded["ao3lib.ao3.background"] = nil
package.loaded["ao3lib.ao3.network"] = nil
package.loaded["ui/network/manager"] = {
    isConnected = function()
        return true
    end,
}
local Network = require("ao3lib.ao3.network")
local Client = require("ao3lib.ao3.client")
local Config = require("ao3lib.core.config")
local cookies, saves = {}, 0
local fallback_enabled = false
Config.readSetting = function(_, key, default)
    if key == "AO3_domain" then return "https://archiveofourown.org" end
    if key == "cookies" then return cookies end
    if key == "html_download_fallback" then return fallback_enabled end
    return default
end
Config.saveSetting = function(_, key, value)
    assert(not H.inChild(), "The worker must not write settings")
    assert(key == "cookies")
    cookies = value
    saves = saves + 1
end
local function element(s)
    return {
        getcontent = function()
            return s
        end,
    }
end
package.loaded.htmlparser.parse = function()
    assert(H.inChild(), "HTML parsing ran in the UI process")
    local user = {
        select = function(_, sel)
            if sel == "h4.heading > a" then return { element("Writer") } end
            if sel:find("/works", 1, true) then return { element("2 works") } end
            if sel:find("/bookmarks", 1, true) then return { element("1 bookmarks") } end
            return {}
        end,
    }
    return {
        select = function(_, sel)
            if sel == "#main" then
                return { {} }
            elseif sel == "li.user" then
                return { user }
            end
            return {}
        end,
    }
end
local requests = os.tmpname()
local function log(line)
    local f = assert(io.open(requests, "ab"))
    f:write(line .. "\n")
    f:close()
end
local slow, status, body = false, 200, "SEARCH"
local location
local cookie_value = "updated"
package.loaded["ssl.https"].request = function(req)
    assert(H.inChild(), "HTTPS ran in the UI process")
    log(req.method)
    if slow then H.sleep(80) end
    assert(req.sink(body))
    req.sink(nil)
    return 1, status, { location = location, ["set-cookie"] = "session=" .. cookie_value .. "; Path=/; HttpOnly" }
end
local origin = { input = "Writer", item_table = {} }
H.UI:show(origin)
local result
Network.run(function()
    result = Client:searchForUsers(origin.input)
end)
assert(result == nil)
H.drain()
assert(result.success and result.result_users[1].username == "Writer")
assert(cookies["https://archiveofourown.org"].session.value == "updated" and saves == 1)
-- Cancelled searches leave the input and cookies untouched, and do not resume.
slow = true
result = nil
Network.run(function()
    result = Client:searchForUsers(origin.input)
end)
H.tick()
H.UI:close(H.stack[#H.stack])
H.drain()
assert(not result and origin.input == "Writer" and saves == 1)
slow = false
result = nil
Network.schedule(0, function()
    result = Client:searchForUsers(origin.input)
end)
H.drain()
assert(result.success, "Legacy delayed menu callbacks must keep a network continuation")
-- A worker session check must notify the loaded cache in the parent.
local observed
package.loaded["ao3lib.ao3.mute_cache"] = {
    observeSession = function(status)
        assert(not H.inChild() and not observed)
        observed = status
    end,
}
Network.run(function()
    result = Client:getSessionStatus()
end)
H.drain()
assert(observed == result and not result.success)
package.loaded["ao3lib.ao3.mute_cache"] = nil
-- Recovery runs in the parent. Only the retry can see the refreshed login.
local Session = require("ao3lib.ao3.session")
local domain = "https://archiveofourown.org"
local recoveries = 0
package.loaded["ao3lib.ui.auth"] = {
    recover = function(client)
        assert(client == Client and not H.inChild())
        recoveries = recoveries + 1
        Session:setCookies({ ["set-cookie"] = "session=renewed; Path=/" }, domain)
        return true
    end,
}
Client.getSessionStatus = function()
    return { success = true, logged_in = Session:getCookies(nil, domain) == "session=renewed" }
end
Client.requestAO3Token = function()
    return { success = true, token = "token" }
end
status, location = 302, "/works/123"
local initial = H.read(requests)
Network.run(function()
    result = Client:markForLaterWork("123", false)
end)
H.drain()
assert(result.success and recoveries == 1 and H.read(requests):sub(#initial + 1) == "POST\n")
-- If the fresh login is still rejected, never recursively prompt or post.
Client.getSessionStatus = function()
    return { success = true, logged_in = false }
end
initial = H.read(requests)
Network.run(function()
    result = Client:markForLaterWork("123", false)
end)
H.drain()
assert(result.auth_required and recoveries == 2 and H.read(requests) == initial)
-- A session can expire between the login check and the POST. A second
-- login redirect must stop the operation even if recovery reports success.
Client.getSessionStatus = function()
    return { success = true, logged_in = true }
end
location = "/users/login"
initial = H.read(requests)
Network.run(function()
    result = Client:markForLaterWork("123", false)
end)
H.drain()
assert(result.auth_required and recoveries == 3 and H.read(requests):sub(#initial + 1) == "POST\nPOST\n")
location = nil
package.loaded["ao3lib.ui.auth"] = nil
-- Account POSTs are attempted only once, including an error response.
slow = false
status = 503
body = "<title>Maintenance</title>"
local before = H.read(requests)
Network.run(function()
    result = Client:markForLaterWork("123", false)
end)
H.drain()
assert(not result.success)
local sent = H.read(requests):sub(#before + 1)
assert(sent == "POST\n", "A mutating request must never be retried")
-- Downloads commit only in the parent, after the fresh before_commit check.
local destination = os.tmpname()
local function write(s)
    local f = assert(io.open(destination, "wb"))
    f:write(s)
    f:close()
end
slow = true
status = 200
body = "PK\003\004VALID EPUB"
write("OLD")
Network.run(function()
    result = Client:downloadEpub("https://archiveofourown.org/download/123", destination, true, function()
        assert(not H.inChild(), "before_commit must run against current parent state")
        return H.read(destination) == "OLD", "Book changed"
    end)
end)
H.tick()
write("CHANGED")
H.drain()
assert(not result.success and H.read(destination) == "CHANGED")
slow = false
write("OLD")
Network.run(function()
    result = Client:downloadEpub("https://archiveofourown.org/download/123", destination, true, function()
        assert(not H.inChild())
        return true
    end)
end)
H.drain()
assert(result.success and H.read(destination) == body)
fallback_enabled = true
body = "HTML DOWNLOAD"
package.loaded["ao3lib.library.html_epub"].convert = function(_, path, _, _, _, progress)
    assert(H.inChild())
    progress("Building the EPUB chapters…")
    H.sleep(60)
    local f = assert(io.open(path, "wb"))
    f:write("CONVERTED")
    f:close()
    return 3
end
Network.run(function()
    result = Client:downloadEpub({
        id = "123",
        epub_link = "https://archiveofourown.org/a.epub",
        html_link = "https://archiveofourown.org/a.html",
    }, destination, true)
end)
H.drain()
assert(
    result.success and result.missing_images == 3 and H.read(destination) == "CONVERTED",
    "Publishing a staged conversion must preserve the missing-image count"
)
fallback_enabled = false
slow = true
write("KEEP")
result = nil
Network.run(function()
    result = Client:downloadEpub("https://archiveofourown.org/download/123", destination, true)
end)
H.tick()
H.UI:close(H.stack[#H.stack])
H.drain()
assert(not result and H.read(destination) == "KEEP")
-- Android: system temp fails, but network IPC and EPUB staging still work.
local android_root = os.tmpname()
os.remove(android_root)
assert(os.execute("mkdir " .. android_root) == 0)
assert(os.execute("mkdir " .. android_root .. "/cache") == 0)
package.loaded.datastorage = {
    getDataDir = function()
        return android_root
    end,
}
local existing_lfs = package.loaded["libs/libkoreader-lfs"]
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, mode)
        if path == android_root .. "/cache" then return "directory" end
        return existing_lfs.attributes(path, mode)
    end,
    symlinkattributes = existing_lfs.symlinkattributes,
}
local original_tmpname = os.tmpname
os.tmpname = function()
    error("Android temp unavailable")
end
slow = false
status = 200
body = "PK\003\004VALID EPUB"
write("OLD")
Network.run(function()
    result = Client:downloadEpub("https://archiveofourown.org/download/123", destination, true)
end)
H.drain()
assert(result.success and H.read(destination) == body)
os.tmpname = original_tmpname
package.loaded["libs/libkoreader-lfs"] = existing_lfs
assert(os.execute("rmdir " .. android_root .. "/cache") == 0)
assert(os.execute("rmdir " .. android_root) == 0)
-- Use the actual client wrapper in silent scopes, alongside ordinary AO3
-- browsing. Old background cookies must never undo newer foreground cookies.
local Background = require("ao3lib.ao3.background")
local quiet, foreground
local initial_stack = #H.stack
slow = true
status = 200
body = "SEARCH"
cookie_value = "older"
Background.wrap(function()
    quiet = Client:searchForUsers("background")
end, { silent = true, detached = true })
local forks = H.forks
while H.forks == forks do
    H.tick()
end
assert(#H.stack == initial_stack, "A detached client request displayed a modal overlay")
slow = false
cookie_value = "fresh"
Network.run(function()
    foreground = Client:searchForUsers("foreground")
end)
H.drain()
assert(quiet.success and foreground.success and cookies["https://archiveofourown.org"].session.value == "fresh")
assert(#H.stack == initial_stack)
quiet = nil
foreground = nil
slow = true
cookie_value = "foreground"
Network.run(function()
    foreground = Client:searchForUsers("foreground")
end)
forks = H.forks
while H.forks == forks do
    H.tick()
end
slow = false
cookie_value = "background"
Background.wrap(function()
    quiet = Client:searchForUsers("background")
end, { silent = true, detached = true })
H.drain()
assert(quiet.success and foreground.success and cookies["https://archiveofourown.org"].session.value == "foreground")
os.remove(requests)
os.remove(destination)
assert(#H.warnings == 0, "An asynchronous continuation failed")
print(
    "PASS: HTTPS and parsing in real workers; cookies applied only by parent; search cancellation preserves input; POST once; staged downloads recheck/commit only in parent; cancel keeps existing EPUB"
)
