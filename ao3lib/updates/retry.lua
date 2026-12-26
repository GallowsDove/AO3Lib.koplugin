local Limit = require("ao3lib.ao3.rate_limit")
local M = {}

-- Only the persistent queue can reconstruct a missing 429 deadline.
-- Interactive transfers must never replay a committed download.
function M.decide(failure, mode, unexpected)
    if not failure then return end
    local persistent = mode == "persistent"
    local limited = failure.status == 429
    if limited and not failure.downloaded and (persistent or failure.retry_at) then
        local now = os.time()
        local deadline = failure.retry_at or now + (Limit.delay(failure.response_headers, now) or 60)
        if persistent then
            deadline = math.max(deadline, now + require("ao3lib.updates.pacing").delay("check"))
        end
        return "resume", deadline
    end
    if failure.retry_later or (unexpected or 0) >= 3 then
        local now = os.time()
        local fallback = (persistent or limited) and 60 or 30
        return "pause", now + (Limit.delay(failure.response_headers, now) or fallback)
    end
end
return M
