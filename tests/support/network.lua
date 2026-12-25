-- Connected by default. Call offline() to exercise Wi-Fi continuations.
local H = dofile("tests/support/widgets.lua")
H.connected, H.prompts = true, 0
local function stub(name, value)
    package.loaded[name] = value
end
stub("ui/network/manager", {
    isConnected = function()
        return H.connected
    end,
    runWhenConnected = function(_, callback)
        assert(type(callback) == "function", "connection must have a continuation")
        H.prompts = H.prompts + 1
        H.pending = callback
    end,
})
function H.connect()
    assert(H.pending, "no pending operation")
    local callback = H.pending
    H.pending, H.connected = nil, true
    callback()
end
function H.offline()
    H.connected, H.pending = false, nil
end
stub("logger", { dbg = function() end })
stub("util", {
    trim = function(s)
        return s:match("^%s*(.-)%s*$")
    end,
})
stub("ao3lib.core.config", {
    readSetting = function(_, key, default)
        if key == "AO3_domain" then return "https://archiveofourown.org" end
        if key == "formatted_work_view" then return false end
        return default
    end,
})
for _, name in ipairs({
    "ui/bidi",
    "ui/event",
    "dispatcher",
    "ao3lib.ui.search",
    "ao3lib.ui.search_filters_menu",
    "apps/filemanager/filemanagerutil",
    "apps/reader/readerui",
    "ao3lib.ui.bookmark_dialog",
}) do
    stub(name, {})
end
stub("htmlparser", {})
stub("ao3lib.library.epub", {})
stub("ao3lib.library.history", {
    checkIfStored = function() end,
    recheckOnAccess = function() end,
    update = function() end,
    flushPending = function() end,
})
stub("libs/libkoreader-lfs", { attributes = function() end })
H.client = {}
package.loaded["ao3lib.ao3.client"] = H.client
return H
