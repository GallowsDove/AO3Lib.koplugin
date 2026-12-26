-- Real workers must hand confirmed identities back to the parent without
-- extending the TTL or publishing a result from a previous login.
local koreader = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
package.path = koreader .. "/common/?.lua;../koreader/common/?.lua;" .. package.path
local htmlparser = require("htmlparser")
local H = dofile("tests/support/client.lua")
package.loaded.htmlparser = htmlparser
local A = dofile("tests/support/async.lua")
package.loaded["ao3lib.ao3.background"] = nil
package.loaded["ao3lib.ao3.network"] = nil
package.loaded["ui/network/manager"] = {
    isConnected = function()
        return true
    end,
}
local Network = require("ao3lib.ao3.network")
local Session = require("ao3lib.ao3.session")
local client = H.client
local log = os.tmpname()
local now, domain = 1000, "https://archiveofourown.org"
local config = require("ao3lib.core.config")
local read = config.readSetting
config.readSetting = function(self, key, ...)
    if key == "AO3_domain" then return domain end
    return read(self, key, ...)
end
os.time = function()
    return now
end
local signed_in = true
local account = "Writer"
package.loaded["ssl.https"].request = function(req)
    assert(A.inChild())
    local file = assert(io.open(log, "a"))
    file:write(req.url, "\n")
    file:close()
    if req.url ~= domain then
        req.sink(
            [[<body class="logged-in"><header role="banner"><ul id="greeting">
            <a href="/users/Other/works">Works</a>
            <script>var link = '<a href="/users/Fake">';</script>
            <a href="/users/]]
                .. account
                .. [[">Me</a></ul></header><div id="main"><a href="/users/Author">Author</a></div></body>]]
        )
        req.sink(nil)
        return 1, 200, { ["set-cookie"] = "_otwarchive_session=rotated" .. now .. "; Path=/" }
    end
    req.sink(
        signed_in and '<body class="logged-in"><a href="/users/Writer">Writer</a><div id="main"></div></body>'
            or '<body class="logged-out"><div id="main"></div></body>'
    )
    req.sink(nil)
    return 1, 200, {}
end
local function run(fn)
    local result
    Network.run(function()
        result = fn()
    end)
    A.drain()
    return assert(result)
end
local function history()
    return client:getWorksFromAccountHistory(false, 1)
end
local function status()
    return client:getSessionStatus()
end
local function calls()
    local _, n = A.read(log):gsub("\n", "")
    return n
end
-- Load only the requested group in the parent. The nested session lookup
-- runs in the worker, and the next status read should hit the parent cache.
local prefix = "ao3lib.ao3.client."
assert(not package.loaded[prefix .. "users"] and not package.loaded[prefix .. "account"])
assert(run(history).success and calls() == 2)
assert(package.loaded[prefix .. "users"] and not package.loaded[prefix .. "account"])
local forks = A.forks
local cached = run(status)
assert(not package.loaded[prefix .. "account"])
cached.username = "changed"
assert(A.forks == forks and cached.logged_in and calls() == 2)
now = 1029
assert(run(history).success and calls() == 3)
assert(A.read(log):match("/users/Writer/readings[^\n]+\n$"))
now = 1030
assert(run(history).success and calls() == 5)
domain = "https://example.org"
assert(run(status).logged_in and calls() == 6)
assert(package.loaded[prefix .. "account"] and not package.loaded[prefix .. "bookmarks"])
Session:setCookies({ ["set-cookie"] = "session=new; Path=/users" }, domain)
assert(run(status).logged_in and calls() == 7)
account = "Other"
now = now + 1
assert(run(history).success and calls() == 8)
assert(not Session.cachedStatus(), "a different account must invalidate the cached identity")
signed_in = false
assert(not run(function()
    return client:getSessionStatus(true)
end).logged_in and calls() == 9)
assert(not run(status).logged_in and calls() == 10)
local rev = Session.statusRevision()
Session.invalidateStatus()
Session.applyStatus({ username = "stale", checked_at = now }, rev)
assert(not Session.cachedStatus())
local User = require("ao3lib.ao3.user_parser")
local link = '<a href="/users/Writer">Writer</a>'
local header = '<body class="logged-in"><div id="header">'
local main = '<div id="main">' .. link .. "</div></body>"
local function missing(html, expected)
    local username, reason = User.parseIdentity(html)
    assert(not username and reason == expected, tostring(reason))
end
missing(header .. "</div>" .. main, "missing_user_links")
missing('<body class="logged-out">' .. link .. main, "unknown_session")
missing(header .. link, "missing_main")
missing(header .. '<a href="/users/Other/works">Works</a></div>' .. main, "missing_profile_link")
for _, nav in ipairs({
    header .. "<div></div>" .. link .. "</div>",
    '<body class="home logged-in"><nav><!--' .. link .. '--><a href="/users/Other">Other</a></nav>',
    [[<body class="logged-in"><ul id="greeting"><li><a href='/users/Writer'>Writer</a></li></ul>]],
}) do
    local html = nav .. main
    local identity = assert(User.parseIdentity(html))
    assert(identity == User.parseSession(htmlparser.parse(html)).username)
end
-- The form GET can both rotate the cookie and confirm an identity. The
-- next worker must use the parent's published revision, not the child's.
signed_in = true
assert(run(status).username == "Writer")
local before = calls()
package.loaded["ssl.https"].request = function(req)
    assert(A.inChild())
    local file = assert(io.open(log, "a"))
    file:write(req.url, "\n")
    file:close()
    if req.method == "GET" then
        assert(req.url == domain .. "/series/12")
        req.sink([[<body class="logged-in"><a href="/users/Writer">Writer</a>
            <div id="main"><div id="bookmark-form"><form action="/bookmarks/45">
            <input name="authenticity_token" value="embedded"></form></div></div></body>]])
        req.sink(nil)
        return 1, 200, { ["set-cookie"] = "_otwarchive_session=updated; Path=/" }
    end
    assert(req.method == "POST" and req.url == domain .. "/bookmarks/45")
    assert(req.headers["X-CSRF-Token"] == "embedded")
    return 1, 302, { location = "/bookmarks/45" }
end
local editor = run(function()
    return client:getUsersSeriesBookmark(12)
end)
assert(editor.success and editor.bookmark_id == "45")
local saved = run(function()
    return client:updateBookmark(12, "45", "New notes", nil, nil, false, false, "series", editor.form_state)
end)
assert(saved.success and calls() == before + 2)
os.remove(log)
