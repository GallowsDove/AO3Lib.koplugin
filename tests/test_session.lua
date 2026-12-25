local copy = require("ao3lib.core.table").deepCopy
local saved, writes = {}, 0
package.loaded["ao3lib.core.config"] = {
    readSetting = function(_, key)
        assert(key == "cookies")
        return copy(saved)
    end,
    saveSetting = function(_, key, value)
        assert(key == "cookies")
        saved = copy(value)
        writes = writes + 1
    end,
}

local Session = require("ao3lib.ao3.session")
local origin = "https://archiveofourown.org"
local url = origin .. "/users/login"
local headers = Session.getDefaultHeaders()
headers.Cookie = "request-only"
assert(not Session.getDefaultHeaders().Cookie)

assert(Session:getCookies(nil, url) == "")
Session:setCookies({ ["set-cookie"] = "session=first; Secure; Path=/users" }, url)
assert(writes == 1 and saved[origin].session.value == "first")
assert(Session:getCookies(nil, "https://example.org/users/login") == "")
assert(Session:getCookies(nil, origin .. "/works") == "")
assert(Session:getCookies({ view_adult = "true" }, url) == "session=first; view_adult=true")
assert(Session:getCookies(nil, url) == "session=first")

-- Simulate the fork with an independent module instance and settings snapshot.
local worker = dofile("ao3lib/ao3/session.lua")
worker.beginWorker(Session.loadCookies())
assert(worker.inWorker() and not Session.inWorker())
worker:setCookies({}, url)
assert(not worker.changedCookies())
worker:setCookies({ ["set-cookie"] = "session=second; Path=/" }, url)
assert(worker:getCookies(nil, url) == "session=second")
assert(Session:getCookies(nil, url) == "session=first" and writes == 1)
worker:setCookies({ ["set-cookie"] = "session=; Max-Age=0; Path=/" }, url)
assert(worker:getCookies(nil, url) == "" and writes == 1)
Session.saveCookies(worker.changedCookies())
assert(Session:getCookies(nil, url) == "" and writes == 2)
print("PASS: session headers, origin scoping, worker updates and parent publication")
