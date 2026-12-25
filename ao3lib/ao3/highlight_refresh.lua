-- Work views request both account lists in the same UI tick.
local M = {}
local pending

local function fetch(favorites, mutes)
    local client = require("ao3lib.ao3.client")
    if favorites and mutes then return client:getAccountHighlights() end
    if favorites then return { favorites = client:getFavoriteTags(true) } end
    return { mutes = client:getMutedUsers(true) }
end

function M.queue(key, current, complete)
    local job = { current = current, complete = complete }
    if pending then
        pending[key] = job
        return
    end
    pending = { [key] = job }
    require("ui/uimanager"):nextTick(function()
        local jobs = pending
        pending = nil
        for name, item in pairs(jobs) do
            if not item.current() then jobs[name] = nil end
        end
        if not next(jobs) then return end
        require("ao3lib.ao3.background").wrap(function()
            local ok, result = pcall(fetch, jobs.favorites, jobs.mutes)
            for name, item in pairs(jobs) do
                item.complete(ok and result and result[name])
            end
        end, { silent = true, detached = true })
    end)
end
return M
