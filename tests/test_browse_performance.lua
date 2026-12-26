local H = dofile("tests/support/client.lua")
local node = dofile("tests/support/html.lua").node
local log = require("ao3lib.core.logger")
local messages = {}
require("logger").dbg = function(message)
    if message:find("^AO3 PERF") then messages[#messages + 1] = message end
end
package.loaded.socket = { gettime = os.clock }
log.nowMs = function()
    return os.clock() * 1000
end
local work = node(nil, "", { ["h4.heading > a"] = { node({ href = "/works/42" }, "Title") } })
require("htmlparser").parse = function()
    return node(nil, "", { ["#main"] = { node() }, ["li.work"] = { work, node(), work } })
end
for _, level in ipairs({ "info", "performance" }) do
    log.setLevel(level)
    H.enqueue(H.response(200, "LIST"))
    local result = H.client:getWorksFromUserPage("Writer", "Ink", "works")
    assert(result.success and result.works[1].id == 42 and result.works[2].is_unavailable and result.works[3].id == 42)
    if level == "info" then assert(#messages == 0) end
end
assert(#messages == 3)
assert(messages[1]:match("response: bytes=4 .*assemble_ms=.*validate_ms="))
assert(messages[2]:match("html: bytes=4 parse_ms="))
assert(messages[2]:find("fallback=no_items", 1, true))
assert(messages[3]:match("work list: works=3 .*metadata_ms=.*selectors_ms=.*tags_ms=.*series_ms=.*stats_ms="))
