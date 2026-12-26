local M = require("ao3lib.ao3.account_cache").new({
    key = "mutes",
    keep_list = true,
    field = "users",
    warning = "AO3 mute refresh failed:",
    -- Release work views waiting for the initial mute list even on failure.
    notify_failure = true,
})
function M.match(work)
    local out = {}
    for _, name in ipairs(work.author_accounts or {}) do
        local account = M.lookup(name)
        if account then out[#out + 1] = account end
    end
    return out
end
return M
