-- Exercise the client and HTTP layer with a queued transport, DOM fixtures
-- and simulated account lookups.
local H = dofile("tests/support/client.lua")
local Client, response = H.client, H.response
local node = dofile("tests/support/html.lua").node
local login = '<body class="logged-out"><div id="main"><form action="/users/login"></form></div></body>'
local confirmed = '<div id="main"><div class="notice">Bookmark saved.</div></div>'
local rejected = '<div id="error">Invalid collection</div>'
local parse = require("htmlparser").parse
require("htmlparser").parse = function(body)
    if body == login then
        return node(nil, "", {
            ["body.logged-out"] = { node() },
            ["#main form"] = { node({ action = "/users/login" }) },
        })
    elseif body == confirmed then
        return node(nil, "", { ["#main"] = { node() }, [".notice"] = { node() } })
    elseif body == rejected then
        return node(nil, "", { ["#error"] = { node(nil, "Invalid collection") } })
    elseif body == "COMMENT" then
        return node(nil, "", {
            ["#comment_for_12"] = {
                node({ action = "/works/12/comments" }, "", {
                    input = {
                        node({ name = "authenticity_token", value = "csrf" }),
                        node({ name = "comment[pseud_id]", value = "7" }),
                    },
                }),
            },
        })
    elseif body == "MUTE" then
        return node(nil, "", { form = { node({ action = "/users/Writer/muted/users?muted_id=Other" }) } })
    end
    return parse(body)
end
Client.getSessionStatus = function()
    return { success = true, logged_in = true, username = "Writer" }
end
Client.getAccountPseudID = function()
    return { success = true, pseud_id = "7" }
end
Client.getFavoriteTagState = function()
    return { success = true, action = "/favorite_tags", tag_id = "7" }
end
Client.getMutedUsers = function()
    return { success = true, username = "Writer", users = {} }
end

local actions = {
    { "create bookmark", "updateBookmark", 12, false, "Notes" },
    { "edit bookmark", "updateBookmark", 12, "45", "Notes" },
    { "delete bookmark", "deleteBookmark", "45" },
    { "mark for later", "markForLaterWork", 12, false },
    { "mark as read", "markForLaterWork", 12, true },
    { "kudos", "kudosWork", 12 },
    { "subscribe", "setSubscription", "Work", 12 },
    { "unsubscribe", "deleteSubscription", "45" },
    { "favorite", "setFavoriteTag", "Tag", true },
    { "mute", "setMutedUser", "Other", true, confirm = true },
    { "comment", "commentOnWork", "Text", 12, comment = true },
}
local now = os.time()
local real_time = os.time
os.time = function(t)
    if t then return real_time(t) end
    return now
end
local limited = response(429, "", { ["retry-after"] = "75" })
local cases = {
    { "login page", response(200, login), auth = true },
    { "login redirect", response(302, "", { location = "/users/login?return_to=/works/12" }), auth = true },
    { "maintenance", response(200, "<title>Maintenance</title>"), retry = true },
    { "unrelated HTML", response(200, "<html><title>News</title></html>") },
    { "empty body", response(200) },
    { "external redirect", response(302, "", { location = "https://example.org/works/12" }) },
    { "missing destination", response(302) },
    { "forbidden", response(403) },
    { "rate limited", limited, retry = true },
    { "server error", response(500), retry = true },
    { "disconnected", { error = "closed" } },
    { "missing token", response(200), preflight = true },
    { "rate limited before submission", limited, preflight = true, retry = true },
}

for _, action in ipairs(actions) do
    for _, case in ipairs(cases) do
        local label = action[1] .. " / " .. case[1]
        local before = #H.calls
        if action.confirm then H.enqueue(response(200, "MUTE")) end
        if not case.preflight then H.enqueue(response(200, action.comment and "COMMENT" or "TOKEN")) end
        H.enqueue(case[2])
        local result = Client[action[2]](Client, unpack(action, 3))
        assert(not result.success and type(result.error) == "string" and result.error ~= "", label)
        assert((result.auth_required == true) == (case.auth == true), label .. ": authentication")
        if case.retry then assert(result.retry_later, label .. ": missing backoff") end
        if case[2].status == 429 then
            now = now + 75 -- independent actions run after the previous cooldown
            assert(result.status == 429 and result.response_headers["retry-after"] == "75", label)
        end
        local posts = 0
        for i = before + 1, #H.calls do
            if H.calls[i].method == "POST" then posts = posts + 1 end
        end
        assert(#H.queue == 0 and posts == (case.preflight and 0 or 1), label .. ": unexpected request count")
    end
end
H.enqueue(response(200, "TOKEN"), response(200, confirmed))
assert(Client:updateBookmark(12, "45", "New notes").success)
H.enqueue(response(200, "TOKEN"), response(200, rejected))
local invalid = Client:updateBookmark(12, "45", "New notes")
assert(not invalid.success and invalid.error:find("Invalid collection", 1, true))
H.enqueue(response(200, "TOKEN"), response(201))
assert(Client:kudosWork(12).success)
H.enqueue(response(200, "TOKEN"), response(302, "", { location = "https://archiveofourown.org/works/12" }))
assert(Client:markForLaterWork(12, true).success)
print("PASS: account response validation, rate limits, missing tokens and single POST attempts")
