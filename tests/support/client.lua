-- Load the real client against a queued transport and in-memory settings.
dofile("tests/support/i18n.lua")
local H = { translations = {}, resets = 0, parses = 0, warnings = 0 }
local function stub(name, value)
    package.loaded[name] = value
end
stub("gettext", function(s)
    return H.translations[s] or s
end)
local queue, calls, timeouts = {}, {}, {}
local function enqueue(...)
    for _, r in ipairs({ ... }) do
        queue[#queue + 1] = r
    end
end
local function response(status, body, headers)
    return { status = status, body = body or "", headers = headers or {} }
end
stub("ssl.https", {
    request = function(req)
        assert(req.redirect == false)
        calls[#calls + 1] =
            { url = req.url, method = req.method, headers = req.headers, body = req.source and req.source() }
        local r = assert(table.remove(queue, 1), "unexpected request")
        if r.throw then error("TLS exception") end
        if r.body then assert(req.sink(r.body)) end
        if r.after then r.after() end
        if r.timeout then return nil, "timeout" end
        if r.error then return nil, r.error end
        return 1, r.status, r.headers
    end,
})
stub("socketutil", {
    FILE_BLOCK_TIMEOUT = 15,
    FILE_TOTAL_TIMEOUT = 60,
    set_timeout = function(_, block, total)
        timeouts[#timeouts + 1] = { block, total }
    end,
    reset_timeout = function()
        H.resets = H.resets + 1
    end,
})
stub("socket.url", {
    absolute = function(base, rel)
        if rel:match("^https?://") then return rel end
        return base:match("^https?://[^/]+") .. rel
    end,
})
stub("logger", {
    dbg = function() end,
    warn = function()
        H.warnings = H.warnings + 1
    end,
})
local settings = { cookies = {} }
stub("ao3lib.core.config", {
    readSetting = function(_, key)
        if key == "AO3_domain" then return "https://archiveofourown.org" end
        return settings[key]
    end,
    saveSetting = function(_, key, value)
        settings[key] = value
    end,
})
stub("util", {})
stub("ltn12", {
    sink = {
        table = function(t)
            return function(chunk)
                if chunk then t[#t + 1] = chunk end
                return 1
            end
        end,
    },
    source = {
        string = function(s)
            local sent = false
            return function()
                if not sent then
                    sent = true
                    return s
                end
            end
        end,
    },
})
stub("dkjson", {
    decode = function(s)
        if s == "TOKEN" then return { token = "csrf" } end
        if s == "COLLECTIONS" then return { { name = "Collection" } } end
        return nil, 1, "invalid JSON"
    end,
})
local node = dofile("tests/support/html.lua").node
stub("htmlparser", {
    parse = function(body)
        H.parses = H.parses + 1
        if body == "PARSER EXCEPTION" then error("malformed HTML") end
        return {
            select = function(_, selector)
                if (body == "PROFILE" or body == "BROKEN PROFILE") and selector == "div.primary > h2.heading" then
                    return { node(nil, "Writer") }
                end
                if body == "PROFILE" and selector == "[href$='Writer/bookmarks']" then
                    return { node(nil, "My Bookmarks") }
                end
                if body == "BROKEN PROFILE" and selector == "div #user-fandoms > ol > li" then
                    return {
                        {
                            select = function()
                                return {}
                            end,
                        },
                    }
                end
                if
                    (body == "SEARCH" or body == "SESSION" or body:find("logged%-in") or body:find("logged%-out"))
                    and selector == "#main"
                then
                    return { node(nil, "main") }
                end
                if body == "SEARCH" and selector == "#main > h3" then return { node(nil, "0 Found") } end
                local tag_page = body:match("^TAG PAGE (%d)$")
                if tag_page then
                    if selector == "#main" or selector == "ol.pagination" then return { node(nil, "") } end
                    if selector == "ol.pagination .current" then return { node(nil, tag_page) } end
                    if selector == "ol.pagination li.next a" and tag_page == "1" then return { node(nil, "Next") } end
                    if selector == "li.work" then
                        local works = {}
                        for i = 1, 20 do
                            works[i] = {
                                select = function()
                                    return {}
                                end,
                            }
                        end
                        return works
                    end
                end
                if body:find("logged%-out") and selector == "body.logged-out" then return { node(nil, "body") } end
                if body:find("logged%-in") and selector == "body.logged-in" then return { node(nil, "body") } end
                if body:find("logged%-in") and selector == 'a[href^="/users/"]' then
                    return { node({ href = "/users/Writer" }, "Writer") }
                end
                return {}
            end,
        }
    end,
})
H.queue, H.calls, H.timeouts = queue, calls, timeouts
H.enqueue, H.response, H.settings = enqueue, response, settings
H.client = require("ao3lib.ao3.client")
function H.installArchive()
    stub("libs/libkoreader-lfs", {
        attributes = function(path)
            local f = io.open(path, "rb")
            if f then
                f:close()
                return "file"
            end
        end,
    })

    local Reader = {}
    function Reader:new()
        return setmetatable({}, { __index = self })
    end
    function Reader:open(path)
        local file = assert(io.open(path, "rb"))
        local content = file:read("*a")
        file:close()
        self.valid = content == "PK\003\004VALID EPUB"
        self.entries = self.valid and { ["META-INF/container.xml"] = {}, mimetype = {} } or {}
        return self.valid
    end
    function Reader:iterate()
        return function()
            return nil
        end
    end
    function Reader:extractToMemory()
        return "application/epub+zip"
    end
    function Reader:close() end
    stub("ffi/archiver", { Reader = Reader })
end
return H
