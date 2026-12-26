local koreader = os.getenv("KOREADER_DIR") or "/usr/lib/koreader"
package.path = koreader .. "/common/?.lua;../koreader/common/?.lua;" .. package.path
local htmlparser = require("htmlparser")
dofile("tests/support/client.lua")
local Client = require("ao3lib.ao3.client")
local Parser = require("ao3lib.ao3.muted_users")
local node = dofile("tests/support/html.lua").node
local function list(entries, next_page)
    local items = {}
    for _, entry in ipairs(entries) do
        items[#items + 1] = node(nil, nil, {
            a = {
                node({ href = "/users/" .. entry.name .. "/pseuds/Pseud" }),
                node({ href = "/users/Writer/muted/users/" .. entry.id .. "/confirm_unmute" }),
            },
        })
    end
    local nextlinks = next_page and { node({ href = "?page=" .. next_page, rel = "next" }, "Next") } or {}
    return node(nil, nil, {
        ["#main"] = { node() },
        ["body.logged-in"] = { node() },
        ['a[href^="/users/"]'] = { node({ href = "/users/Writer" }) },
        form = { node({ action = "/users/Writer/muted/users/confirm_mute" }) },
        ["li.user.pseud.blurb"] = items,
        ["ol.pagination a"] = nextlinks,
    })
end
local embedded, expired, identity, post_list
local function confirm(action, delete)
    local inputs = delete and { node({ name = "_method", value = "delete" }) } or {}
    if embedded then inputs[#inputs + 1] = node({ name = "authenticity_token", value = embedded }) end
    return node(nil, nil, {
        ["#main"] = { node() },
        ["body.logged-in"] = identity and { node() } or {},
        ['a[href^="/users/"]'] = identity and { node({ href = "/users/" .. identity }) } or {},
        form = {
            node({ action = action }, nil, { input = inputs }),
        },
    })
end
local entries, next_page = Parser.page(list({ { name = "Muted", id = "12" } }, 2), "Writer")
assert(entries[1].name == "Muted" and entries[1].id == "12" and next_page == 2)
assert(not Parser.page(node(), "Writer"))
assert(Parser.confirm(confirm("/users/Writer/muted/users?muted_id=Muted"), "/users/Writer/muted/users", false))
assert(not Parser.confirm(confirm("/evil?muted_id=x"), "/users/Writer/muted/users", false))
local original = htmlparser.parse
local muted = false
require("htmlparser").parse = function(body)
    if body == "LIST" or body == "<LIST>" then return list(muted and { { name = "Muted", id = "12" } } or {}) end
    if body == "CONFIRM" then
        return confirm(muted and "/users/Writer/muted/users/12" or "/users/Writer/muted/users?muted_id=Muted", muted)
    end
    return original(body)
end
local logins, tokens = 0, 0
Client.getSessionStatus = function()
    logins = logins + 1
    return { success = true, logged_in = true, username = "Writer" }
end
Client.requestAO3Token = function()
    tokens = tokens + 1
    return { success = true, token = "csrf" }
end
local requests = {}
require("ssl.https").request = function(req)
    local body, code
    requests[#requests + 1] = { url = req.url, method = req.method, body = req.source and req.source() }
    if req.url:find("token_dispenser", 1, true) then
        body, code = "TOKEN", 200
    elseif req.method == "POST" then
        muted = not muted
        body, code = post_list and "<LIST>" or "OK", 200
    elseif req.url:find("confirm_", 1, true) then
        body, code = "CONFIRM", 200
        if identity then
            local action = muted and "/12" or "?muted_id=Muted"
            body = '<body class="logged-in"><a href="/users/'
                .. identity
                .. '">Me</a><div id="main">'
                .. '<form action="/users/Writer/muted/users'
                .. action
                .. '">'
                .. (muted and '<input name="_method" value="delete">' or "")
                .. '<input name="authenticity_token" value="from_form"></form></div></body>'
        end
    else
        body, code = expired and '<body class="logged-out"></body>' or "LIST", 200
    end
    req.sink(body)
    return 1, code, {}
end
local result = Client:setMutedUser("Muted", true)
assert(result.success and result.users[1].name == "Muted")
local posted
for _, req in ipairs(requests) do
    if req.method == "POST" then posted = req end
end
assert(posted.url:find("muted_id=Muted", 1, true) and posted.body:find("authenticity_token=csrf", 1, true))
assert(logins == 1 and tokens == 1)
local before = #requests
local self_mute = Client:setMutedUser("wRiTeR", true, result)
assert(not self_mute.success and self_mute.error == "You cannot mute yourself.")
assert(#requests == before and logins == 1)
embedded = "from_form"
result = Client:setMutedUser("Muted", false, result)
assert(#requests == before + 3 and logins == 2 and tokens == 1)
assert(requests[before + 2].body:find("authenticity_token=from_form", 1, true))
assert(result.success and #result.users == 0)
for _, req in ipairs(requests) do
    if req.method == "POST" then posted = req end
end
assert(posted.url:match("/muted/users/12$") and posted.body:find("_method=delete", 1, true))
before = #requests
identity = "Other"
assert(not Client:setMutedUser("Muted", true, result).success and #requests == before + 1)
assert(requests[#requests].method == "GET" and not muted)
identity = "Writer"
before = #requests
local checks = logins
post_list = true
result = Client:setMutedUser("Muted", true, result)
assert(result.success and result.users[1].id == "12" and #requests == before + 2 and logins == checks)
post_list = false
before = #requests
result = Client:setMutedUser("Muted", false, result)
assert(result.success and #requests == before + 3 and logins == checks)
before = #requests
result.fetched_at = os.time() - 301
result = Client:setMutedUser("Muted", true, result)
assert(result.success and #requests == before + 4)
expired = true
before = #requests
local failed = Client:setMutedUser("Muted", false, result)
assert(not failed.success and not failed.auth_required and #requests == before + 3)
assert(not Client:setMutedUser("../unsafe", true).success)
print("PASS: mute list parsing, pagination, confirmation validation, authenticated mute and unmute")
