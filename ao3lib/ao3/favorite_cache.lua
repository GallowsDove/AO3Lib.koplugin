local M = require("ao3lib.ao3.account_cache").new({
    key = "favorites",
    field = "tags",
    warning = "AO3 favorite highlight refresh failed:",
})
M.changed = M.set
return M
