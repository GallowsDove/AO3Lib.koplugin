-- Run from the plugin directory: luajit tests/test_failures.lua
package.path = "./?.lua;" .. package.path
local function stub(name, value)
    package.loaded[name] = value
end
local translations = {}
stub("gettext", function(s)
    return translations[s] or s
end)
local queue, calls, resets, parses, warnings, timeouts = {}, {}, 0, 0, 0, {}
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
        resets = resets + 1
    end,
})
stub("socket.url", {
    absolute = function(base, rel)
        if rel:match("^https?://") then return rel end
        return base:match("^https?://[^/]+") .. rel
    end,
})
stub("ffi/util", {
    template = function(s, ...)
        local args = { ... }
        return (s:gsub("%%(%d)", function(i)
            return tostring(args[tonumber(i)])
        end))
    end,
})
stub("logger", {
    dbg = function() end,
    warn = function()
        warnings = warnings + 1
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
local function element(content, attrs)
    return {
        getcontent = function()
            return content
        end,
        attributes = attrs or {},
    }
end
stub("htmlparser", {
    parse = function(body)
        parses = parses + 1
        if body == "PARSER EXCEPTION" then error("malformed HTML") end
        return {
            select = function(_, selector)
                if (body == "PROFILE" or body == "BROKEN PROFILE") and selector == "div.primary > h2.heading" then
                    return { element("Writer") }
                end
                if body == "PROFILE" and selector == "[href$='Writer/bookmarks']" then
                    return { element("My Bookmarks") }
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
                    return { element("main") }
                end
                if body == "SEARCH" and selector == "#main > h3" then return { element("0 Found") } end
                local tag_page = body:match("^TAG PAGE (%d)$")
                if tag_page then
                    if selector == "#main" or selector == "ol.pagination" then return { element("") } end
                    if selector == "ol.pagination .current" then return { element(tag_page) } end
                    if selector == "ol.pagination li.next a" and tag_page == "1" then return { element("Next") } end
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
                if body:find("logged%-out") and selector == "body.logged-out" then return { element("body") } end
                if body:find("logged%-in") and selector == "body.logged-in" then return { element("body") } end
                if body:find("logged%-in") and selector == 'a[href^="/users/"]' then
                    return { element("Writer", { href = "/users/Writer" }) }
                end
                return {}
            end,
        }
    end,
})
local Client = require("ao3lib.ao3.client")
local function fails(result, match)
    assert(result.success == false and type(result.error) == "string")
    if match then assert(result.error:find(match, 1, true), result.error) end
end
local maintenance = "<html><title>AO3 is undergoing maintenance</title><body>Try later</body></html>"
local before = parses
enqueue(response(503, maintenance))
fails(Client:getUserData("Writer", "Writer"), "maintenance")
assert(parses == before and #queue == 0)
enqueue(response(200, maintenance))
fails(Client:getUserData("Writer", "Writer"), "maintenance")
assert(parses == before)
enqueue(response(500, "error"))
fails(Client:searchByTag("tag", "title"), "500")
local search_start = #calls
translations["AO3 is rate-limiting requests (HTTP 429). Retry after %1 seconds."] = "Zkuste to za %1 sekund."
enqueue(response(429, "rate limit", { ["retry-after"] = "120" }))
fails(Client:searchByParameters({ ["work_search[title]"] = "Story" }, 1), "Zkuste to za 120 sekund.")
translations = {}
assert(
    #calls == search_start + 1 and calls[#calls].url:find("/works/search?", 1, true),
    "A rate-limited filter search must not issue extra requests"
)
enqueue(response(429, "rate limit"))
fails(Client:searchForUsers("Writer"), "429")
enqueue(response(404, "not found"))
fails(Client:getUserData("Writer", "Writer"), "not found")
enqueue({ throw = true })
fails(Client:getUserData("Writer", "Writer"), "TLS exception")
enqueue({ timeout = true, body = "partial response" })
fails(Client:getUserData("Writer", "Writer"), "timed out")
assert(timeouts[#timeouts][1] == 15 and timeouts[#timeouts][2] == 60)
enqueue({ error = "closed" })
fails(Client:getUserData("Writer", "Writer"), "closed")
enqueue({ error = "wantread" })
fails(Client:getUserData("Writer", "Writer"), "timed out")
enqueue({ body = string.rep("a", 32 * 1024 * 1024 + 1) })
fails(Client:getUserData("Writer", "Writer"), "32 MiB")
assert(resets == #calls, "socket timeouts must be reset after every request")
-- Unknown layouts, optional profile sections, and parser exceptions.
enqueue(response(200, "unexpected page"))
fails(Client:getUserData("Writer", "Writer"), "unexpected response")
enqueue(response(200, "PARSER EXCEPTION"))
fails(Client:getUserData("Writer", "Writer"), "unexpected response")
enqueue(response(200, "BROKEN PROFILE"))
fails(Client:getUserData("Writer", "Writer"), "unexpected response")
enqueue(response(200, "PROFILE"))
local user = Client:getUserData("Writer", "Writer")
assert(user.success and user.user_data.username == "Writer" and user.user_data.total_bookmarks == 0)
enqueue(response(200, "unexpected work page"))
fails(Client:getWorkMetadata("123"), "unexpected response")
enqueue(response(429, "rate limit", { ["retry-after"] = "120" }))
local limited = Client:getWorkMetadata("123")
assert(
    not limited.success
        and limited.status == 429
        and limited.retry_later
        and limited.response_headers["retry-after"] == "120"
)
enqueue(response(404, "missing work"))
local missing = Client:getWorkMetadata("123")
assert(not missing.success and missing.status == 404 and not missing.retry_later)
enqueue(response(200, maintenance))
assert(Client:getWorkMetadata("123").retry_later)
enqueue(response(200, "unexpected search page"))
fails(Client:searchForUsers("Writer"), "unexpected response")
enqueue(response(200, "SEARCH"))
fails(Client:getAccountPseudID("Writer"), "Failed to parse account pseud ID")
enqueue(response(200, "SEARCH"))
assert(Client:searchByTag("A/B & C.D", "title").success)
assert(
    calls[#calls].url
        == "https://archiveofourown.org/tags/A%2As%2AB%20%2Aa%2A%20C%2Ad%2AD/works?page=1&work_search[sort_column]=title"
)
local tag_calls = #calls
fails(Client:searchByTag("   "), "Invalid tag name")
assert(#calls == tag_calls)
local ResultPages = require("ao3lib.ao3.result_pages")
local Paging = require("ao3lib.ao3.work_paging")
enqueue(response(200, "TAG PAGE 1"), response(200, "TAG PAGE 2"))
local tag_ok, tag_first, tag_next = ResultPages.open(function(page)
    return Client:searchByTag("tag", "title", page)
end, { field = "result_works", numbered = true }, error)
assert(tag_ok and #tag_first == 20 and not tag_first.last_page and tag_first.total == nil)
local tag_pager = Paging.get(tag_next)
assert(tag_pager:load(40) and tag_pager.total == 40)
local request_count = #calls
assert(not tag_pager:load(41) and not tag_pager:load(61) and #calls == request_count)
enqueue(response(200, "TAG PAGE 2"))
assert(#tag_next() == 20 and #tag_next() == 0 and #calls == request_count + 1)
enqueue(response(200, "TAG PAGE 2"))
fails(Client:searchByTag("tag", "title", 3), "different tag results page")
enqueue(response(200, "bad JSON"))
fails(Client:searchForCollections("Collection"), "parse collection")
enqueue(response(200, "COLLECTIONS"))
assert(Client:searchForCollections("Collection").collections[1].name == "Collection")
-- Redirect bodies must not contaminate the actual HTML response.
enqueue(
    response(301, "old page", { location = "/moved" }),
    response(302, "other page", { location = "/new" }),
    response(200, "PROFILE")
)
assert(Client:getUserData("Writer", "Writer").success)
assert(calls[#calls].url == "https://archiveofourown.org/new")
for i = 1, 6 do
    enqueue(response(301, "loop", { location = "/loop" }))
end
fails(Client:getUserData("Writer", "Writer"), "too many")
enqueue(response(301, "missing destination"))
fails(Client:getUserData("Writer", "Writer"), "destination")
-- POST failures are never replayed, and intentional login 302s remain visible.
local Http = require("ao3lib.ao3.http")
local handler = {
    getDefaultHeaders = function()
        return {}
    end,
    getCookies = function()
        return ""
    end,
    setCookies = function() end,
}
do
    local url = "https://archiveofourown.org/comments"
    local headers = { Referer = url .. "/new" }
    enqueue(response(302, "redirect", { location = "/comments/42" }))
    local result, body = Http.postForm(handler, url, { ["comment[text]"] = "A+B & A B" }, { headers = headers })
    local call = calls[#calls]
    assert(result.success and result.status == 302 and body == "redirect")
    assert(call.method == "POST" and call.body == "comment%5Btext%5D=A%2BB+%26+A+B")
    assert(call.headers.Referer == url .. "/new" and call.headers["Content-Length"] == tostring(#call.body))
    assert(call.headers["Content-Type"] == "application/x-www-form-urlencoded")
    local count = parses
    enqueue(response(200, "TOKEN"), response(404, "missing"))
    local fetched, raw = Http.get(handler, url)
    assert(fetched.success and raw == "TOKEN")
    local missing, root = Http.getHTML(handler, url)
    assert(missing.status == 404 and not root and parses == count)
end
local data = {}
before = #calls
enqueue({ timeout = true })
fails(Http.request({
    url = "https://archiveofourown.org/comments",
    method = "POST",
    sink = function(s)
        data[#data + 1] = s
        return 1
    end,
}, handler, 3))
assert(#calls == before + 1 and #data == 0)
enqueue(response(302, "", { location = "https://archiveofourown.org/users/Writer" }))
local posted = Http.request({
    url = "https://archiveofourown.org/users/login",
    method = "POST",
    sink = function()
        return 1
    end,
}, handler)
assert(posted.success and posted.status == 302)
enqueue(
    response(200, "SESSION"),
    response(200, "TOKEN"),
    response(302, "", { location = "https://archiveofourown.org/users/Writer" }),
    response(200, '<body class="logged-in"></body>')
)
local events = {}
stub("ao3lib.ao3.favorite_cache", {
    invalidate = function()
        events[#events + 1] = "favorites"
    end,
    ensure = function()
        events[#events + 1] = "ensure"
    end,
    observeSession = function(status)
        events[#events + 1] = status
    end,
})
stub("ao3lib.ao3.mute_cache", {
    invalidate = function()
        events[#events + 1] = "mutes"
    end,
    observeSession = function(status)
        events[#events + 1] = status
    end,
})
translations["Log In"] = "Přihlásit se"
assert(Client:startLoggedInSession("Writer", "C++").success)
translations["Log In"] = nil
assert(calls[#calls - 1].body:find("user%5Bpassword%5D=C%2B%2B", 1, true))
assert(calls[#calls - 1].body:find("commit=Log+In", 1, true))
assert(calls[#calls - 1].body:find("user%%5Bremember_me%%5D=1"))
assert(table.concat(events, ",") == "favorites,mutes,ensure")
enqueue(response(200, '<body class="logged-out"></body>'))
assert(Client.GetSessionStatus == Client.getSessionStatus)
local session = Client:GetSessionStatus()
assert(session.success and not session.logged_in and events[4] == session and events[5] == session and #events == 5)
stub("ao3lib.ao3.favorite_cache", nil)
stub("ao3lib.ao3.mute_cache", nil)
enqueue(response(200, '<body class="logged-in"></body>'), response(200, "TOKEN"), response(503, maintenance))
fails(Client:setWorkSubscription("123", nil), "maintenance")
-- Downloads are staged: failures, maintenance pages, invalid ZIPs, and partial
-- transfers must preserve an existing book and clean up the staging file.
local partials = {}
local realOpen = io.open
io.open = function(path, mode)
    if path:find(".ao3-", 1, true) then partials[path] = true end
    return realOpen(path, mode)
end
local Reader = {}
function Reader:new()
    return setmetatable({}, { __index = self })
end
function Reader:open(path)
    local file = assert(realOpen(path, "rb"))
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
local destination = os.tmpname()
local function writeOld()
    local file = assert(realOpen(destination, "wb"))
    file:write("EXISTING BOOK")
    file:close()
end
local function content()
    local file = assert(realOpen(destination, "rb"))
    local s = file:read("*a")
    file:close()
    return s
end
writeOld()
enqueue(response(200, "PK\003\004VALID EPUB"))
fails(
    Client:downloadEpub("https://archiveofourown.org/downloads/123.epub", destination, true, function()
        return nil, "Source changed during download"
    end),
    "Source changed"
)
assert(content() == "EXISTING BOOK")
for path in pairs(partials) do
    assert(realOpen(path, "rb") == nil)
end
for _, r in ipairs({
    response(503, maintenance),
    response(200, maintenance),
    response(200, "<html>Login required</html>"),
    response(200, "PK\003\004TRUNCATED ZIP"),
    { timeout = true, body = "PK\003\004partial" },
    { throw = true },
}) do
    enqueue(r)
    fails(Client:downloadEpub("https://archiveofourown.org/downloads/123.epub", destination))
    assert(content() == "EXISTING BOOK")
    for path in pairs(partials) do
        assert(realOpen(path, "rb") == nil, "staging file leaked")
    end
end
enqueue(response(302, "redirect body", { location = "/downloads/new.epub" }), response(200, "PK\003\004VALID EPUB"))
assert(Client:downloadEpub("https://archiveofourown.org/downloads/123.epub", destination).success)
assert(timeouts[#timeouts][1] == 120 and timeouts[#timeouts][2] == 300)
assert(content() == "PK\003\004VALID EPUB")
for path in pairs(partials) do
    assert(realOpen(path, "rb") == nil)
end
-- A new download may not overwrite a file that appears after path planning.
stub("libs/libkoreader-lfs", {
    attributes = function(path)
        local f = realOpen(path, "rb")
        if f then
            f:close()
            return "file"
        end
    end,
})
before = #calls
fails(Client:downloadEpub("https://archiveofourown.org/downloads/123.epub", destination, false), "occupied")
assert(#calls == before)
os.remove(destination)
local late = response(200, "PK\003\004VALID EPUB")
late.after = writeOld
enqueue(late)
fails(Client:downloadEpub("https://archiveofourown.org/downloads/123.epub", destination, false), "occupied")
assert(content() == "EXISTING BOOK")
for path in pairs(partials) do
    assert(realOpen(path, "rb") == nil)
end
io.open = realOpen
os.remove(destination)
assert(#queue == 0 and resets == #calls)
assert(warnings > 0)
print(
    "PASS: 503/500/429/404; maintenance HTML; malformed profiles/search/JSON; parser/TLS failures; timeout cleanup; bounded redirects; POST safety; atomic EPUB updates"
)

-- Optional HTML fallback: disabled by default, native preferred, atomic commit.
local source = {
    id = "123",
    epub_link = "https://archiveofourown.org/downloads/123.epub",
    html_link = "https://archiveofourown.org/downloads/123.html",
}
local converted, missing_images = 0, 0
stub("ao3lib.library.html_epub", {
    convert = function(html, path, id)
        assert(html == "HTML DOWNLOAD" and id == "123")
        converted = converted + 1
        local f = assert(realOpen(path, "wb"))
        f:write("CONVERTED EPUB")
        f:close()
        return missing_images
    end,
})
enqueue(response(200, "invalid EPUB"))
fails(Client:downloadEpub(source, destination, true))
assert(converted == 0 and #queue == 0)
settings.html_download_fallback = true
enqueue(response(200, "PK\003\004VALID EPUB"))
assert(Client:downloadEpub(source, destination, true).success and converted == 0)
enqueue(response(200, "invalid EPUB"), response(200, "HTML DOWNLOAD"))
missing_images = 2
local fallback = Client:downloadEpub(source, destination, true)
assert(fallback.success and converted == 1 and fallback.missing_images == 2)
assert(timeouts[#timeouts][1] == 120 and timeouts[#timeouts][2] == 300)
assert(content() == "CONVERTED EPUB")
missing_images = 0
enqueue(response(200, "invalid EPUB"), { timeout = true })
fails(Client:downloadEpub(source, destination, true), "timed out")
assert(content() == "CONVERTED EPUB")
writeOld()
enqueue(response(200, "invalid EPUB"), response(200, "HTML DOWNLOAD"))
fails(
    Client:downloadEpub(source, destination, true, function()
        return false, "Source changed"
    end),
    "Source changed"
)
assert(content() == "EXISTING BOOK")
enqueue(response(200, "invalid EPUB"), response(200, "HTML DOWNLOAD"))
local staged = destination .. ".part"
assert(Client:downloadEpub(source, destination, true, nil, staged).staged == staged)
assert(content() == "EXISTING BOOK")
os.remove(staged)
source.epub_link = nil
enqueue(response(200, "HTML DOWNLOAD"))
assert(Client:downloadEpub(source, destination, true).success)
os.remove(destination)
assert(#queue == 0)
print("PASS: HTML fallback opt-in, EPUB preference, missing EPUB link, staged commits and changed-source protection")

-- Only explicit, valid AO3 logged-out pages establish authentication expiry.
enqueue(response(200, "SESSION"))
local unknown = Client:getSessionStatus()
assert(not unknown.success and unknown.logged_in == nil)
enqueue(response(200, '<body class="logged-out"></body>'))
local expired = Client:kudosWork("123")
assert(not expired.success and expired.auth_required)
enqueue(response(503, maintenance))
local unavailable = Client:getWorksFromAccountHistory(false, 1)
assert(not unavailable.success and not unavailable.auth_required)
enqueue(response(200, "SESSION"))
local malformed = Client:kudosWork("123")
assert(not malformed.success and not malformed.auth_required)
before = #calls
enqueue(response(200, '<body class="logged-out"></body>'))
local silent = Client:getFavoriteTags(true)
assert(not silent.success and not silent.auth_required and #calls == before + 1)
enqueue(response(200, '<body class="logged-in"></body>'), response(200, "INVALID"))
local missing_token = Client:kudosWork("123")
assert(not missing_token.success and not missing_token.auth_required)
assert(missing_token.error:find("Failed to retrieve AO3 token for kudos:", 1, true))
assert(#calls == before + 3 and calls[#calls].method == "GET" and #queue == 0)
print("PASS: unavailable and unrecognized pages never establish expiry; explicit logout blocks submissions")

local log = require("ao3lib.core.logger")
local lines = {}
stub("socket", {
    gettime = function()
        return 1
    end,
})
require("logger").dbg = function(line)
    lines[#lines + 1] = line
end
log.setLevel("debug")
enqueue(
    { timeout = true },
    response(302, "", { location = "https://example.org/next?secret" }),
    response(200, "secret")
)
Http.request({
    url = "https://user:secret@example.org/start?secret#secret",
    sink = function()
        return 1
    end,
}, handler, 2)
assert(#lines == 3 and not table.concat(lines):find("secret"))
assert(lines[1]:find("GET https://example.org/start -> failed", 1, true))
assert(lines[2]:find("302 (attempt 2, redirects 0", 1, true))
assert(lines[3]:find("/next -> 200 (attempt 1, redirects 1", 1, true))
log.setLevel("info")
enqueue(response(200))
Http.request({
    url = "https://example.org/",
    sink = function()
        return 1
    end,
}, handler)
assert(#lines == 3)
