local H = dofile("tests/support/updates.lua")
local Updates = require("ao3lib.updates.checks")
local work = H.fixture("cooldown")
local session = Updates.new({ work })
local now = os.time()
os.time = function()
    return now
end
local original = H.remote.cooldown
local pending, delay
local function schedule(seconds, fn)
    delay, pending = seconds, fn
end
local function tick()
    local fn = pending
    pending = nil
    fn()
end
local Limit = require("ao3lib.ao3.rate_limit")
H.remote.cooldown = Limit.received({ ["Retry-After"] = "90" })
assert(session:run("check", session.entries, nil, schedule))
tick()
assert(session.auto_resume and session.done == 0 and delay == 90 and H.checks == 1)
now = now + 90
H.remote.cooldown = original
tick()
assert(session.done == 1 and not session.auto_resume and H.checks == 2 and not pending)
local download = H.client.downloadEpub
H.client.downloadEpub = function()
    return Limit.received({ ["retry-after"] = "50" })
end
assert(session:run("update", session.entries, nil, schedule))
tick()
assert(session.auto_resume and session.done == 0 and delay == 50)
now = now + 50
H.client.downloadEpub = download
tick()
assert(session.done == 1 and session.entries[1].status == "updated" and H.downloads == 1)
H.remote.cooldown = Limit.received({ ["retry-after"] = "10" })
assert(session:run("check", session.entries, nil, schedule))
tick()
assert(session.auto_resume)
session:stop()
now = now + 10
tick()
assert(not session.auto_resume and not pending and H.checks == 3)
print("PASS: interrupted metadata check and uncommitted download resume once; cancellation wins")
-- A queue started during a shared pause must not prompt for Wi-Fi. Simulate
-- reopening the review after a restart with only its saved state retained.
H.setupReview(schedule)
H.connected = false
local nextwork = H.fixture("restored")
local service = require("ao3lib.updates.service")
local review = service.add({ nextwork })
local blocked = Limit.received({ ["retry-after"] = "80" })
assert(service.check(review.entries))
assert(not H.pending_connection and review.auto_resume and H.persisted.auto_resume)
assert(delay == 80 and review.retry_at == blocked.retry_at)
pending = nil
package.loaded["ao3lib.updates.service"] = nil
service = require("ao3lib.updates.service")
assert(service.get().auto_resume and delay == 80 and #service.pending() == 1)
now = now + 80
tick()
assert(not H.pending_connection and not service.busy() and #service.pending() == 1)
H.connected = true
service.resume()
tick()
assert(#service.pending() == 0 and service.get().done == 1)
print("PASS: persisted automatic review retry waits for Wi-Fi without prompting")
