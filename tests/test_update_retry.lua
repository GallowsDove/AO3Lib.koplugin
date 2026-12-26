local Retry = require("ao3lib.updates.retry")
local now = 1445412420
os.time = function()
    return now
end
package.loaded["ao3lib.updates.pacing"] = {
    delay = function()
        return 4
    end,
}

local function expect(mode, failure, action, delay, unexpected)
    local actual, deadline = Retry.decide(failure, mode, unexpected)
    assert(actual == action and deadline == (delay and now + delay))
end

local failure = { retry_later = true, status = 503 }
expect("persistent", failure, "pause", 60)
expect("interactive", failure, "pause", 30)
failure.response_headers = { ["ReTrY-AfTeR"] = "Wed, 21 Oct 2015 07:29:00 GMT" }
expect("persistent", failure, "pause", 120)
expect("interactive", failure, "pause", 120)
failure.status = 429
expect("persistent", failure, "resume", 120)
expect("interactive", failure, "pause", 120)
failure.retry_at = now + 2
expect("persistent", failure, "resume", 4)
expect("interactive", failure, "resume", 2)
failure.downloaded = true
expect("interactive", failure, "pause", 120)
expect("interactive", { unexpected_response = true }, nil, nil, 2)
expect("interactive", { unexpected_response = true }, "pause", 30, 3)
