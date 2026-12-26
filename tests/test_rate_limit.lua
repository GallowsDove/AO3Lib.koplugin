-- Real fork, fake clock and transport. No network or user settings.
local H = dofile("tests/support/async.lua")
local path = os.tmpname()
os.remove(path)
package.loaded["ao3lib.core.persistent"] = {
    path = function()
        return path
    end,
}
local now = 1445412420
os.time = function()
    return now
end
local Limit = require("ao3lib.ao3.rate_limit")
assert(not Limit.active())
assert(Limit.delay({ ["Retry-After"] = "Wed, 21 Oct 2015 07:28:00 GMT" }, now) == 60)
assert(not Limit.delay({ ["retry-after"] = "Fri, 31 Feb 2023 07:28:00 GMT" }, now))
assert(not Limit.delay({ ["retry-after"] = "-5" }, now))
assert(not Limit.delay({ ["retry-after"] = "0" }, now))

local calls = 0
package.loaded.socketutil = { set_timeout = function() end, reset_timeout = function() end }
package.loaded["socket.url"] = {}
package.loaded["ssl.https"] = {
    request = function()
        calls = calls + 1
        return 1, 429, { ["ReTry-AfTer"] = " 125 " }
    end,
}
local handler = {
    getDefaultHeaders = function()
        return {}
    end,
    getCookies = function() end,
    setCookies = function() end,
}
local http = require("ao3lib.ao3.http")
local function request()
    return http.request({ url = "https://archiveofourown.org/" }, handler, 3)
end
local Background = require("ao3lib.ao3.background")
local image = http.request({ url = "https://images.example.org/pic", image_origin = "archiveofourown.org" }, handler)
assert(image.status == 429 and not Limit.active())
calls = 0
local limited
Background.run(request, function(value)
    limited = value
end)
H.drain()
assert(limited and limited.status == 429 and limited.retry_at == now + 125 and not limited.estimated)
assert(Limit.active().retry_at == limited.retry_at and limited.error:find("2 min 5 sec", 1, true))
now = now + 65
assert(request().error:find("1 min 0 sec", 1, true) and calls == 0)
local prompted = false
package.loaded["ui/network/manager"] = {
    isConnected = function()
        return false
    end,
    runWhenConnected = function()
        prompted = true
    end,
}
require("ao3lib.ao3.network").run(function()
    error("Network callback ran")
end)
assert(not prompted and H.stack[#H.stack].text:find("1 min 0 sec", 1, true))
package.loaded["ao3lib.ao3.rate_limit"] = nil
Limit = require("ao3lib.ao3.rate_limit")
assert(Limit.active().retry_at == limited.retry_at and Limit.metrics().blocked == 2)
-- Concurrent completions cannot shorten a deadline or lose counters.
for _, delay in ipairs({ 90, 180, 30 }) do
    Background.run(function()
        return Limit.received({ ["retry-after"] = delay })
    end, function(result)
        assert(result)
    end)
end
H.drain()
assert(Limit.active().retry_at == now + 180 and Limit.metrics().responses == 4)
Limit.success()
assert(Limit.active(), "Late response cleared an active pause")
now = now + 180
Limit.success()
assert(not Limit.active() and Limit.metrics().streak == 0)
for _, delay in ipairs({ 60, 120, 240, 480, 900, 900 }) do
    local response = Limit.received({})
    assert(response.retry_at == now + delay and response.estimated and response.error:find("estimate"))
    assert(Limit.blocked().retry_at == response.retry_at)
    now = response.retry_at
end
package.loaded["ssl.https"].request = function()
    return 1, 200, {}
end
assert(request().success and Limit.metrics().streak == 0)
assert(Limit.metrics().responses == 10 and Limit.metrics().blocked == 8)
assert(os.remove(path))
assert(os.remove(path .. ".lock"))
print("PASS: shared rate limit, HTTP dates, offline blocking, persistence, backoff and recovery")
