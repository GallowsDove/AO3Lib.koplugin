dofile("tests/support/client.lua")
local Client = require("ao3lib.ao3.client")
local CollectionParser = require("ao3lib.ao3.collection_parser")
local node = dofile("tests/support/html.lua").node
local entry = node(nil, "", {
    [".heading > a:not([class])"] = { node({ href = "/collections/example" }, "Title &amp; More") },
    [".heading > a.owner"] = { node({ href = "/users/owner" }, "Owner") },
    [".heading > a.mod"] = { node({ href = "/users/mod/pseuds/Pseud" }, "Pseud") },
    ["p.type"] = { node(nil, "(Open, Moderated)") },
    [".summary"] = { node(nil, "<p>Full text</p>") },
    [".tags > a.tag"] = { node(nil, "Tag &amp; More") },
    ["dd.works > a"] = { node(nil, "1,200") },
    ["dd.bookmarks > a"] = { node(nil, "33") },
    ["dd.collections > a"] = { node(nil, "4") },
    ["dd.prompts > a"] = { node(nil, "5") },
})
local parsed = CollectionParser.parseUserCollectionsPage(
    node(nil, "", { ["#main"] = { node() }, ["li.collection"] = { entry } })
)[1]
assert(parsed.id == "example" and parsed.title == "Title & More" and parsed.type == "(Open, Moderated)")
assert(
    parsed.authors[1].username == "owner" and parsed.authors[1].pseud == "owner" and parsed.authors[2].pseud == "Pseud"
)
assert(
    parsed.work_count == 1200
        and parsed.bookmark_count == 33
        and parsed.subcollection_count == 4
        and parsed.prompt_count == 5
)
assert(parsed.summary == "Full text" and parsed.tags[1] == "Tag & More")
local no_type = node(nil, "", { [".heading > a:not([class])"] = { node({ href = "/collections/empty" }, "Untyped") } })
assert(
    CollectionParser.parseUserCollectionsPage(
        node(nil, "", { ["#main"] = { node() }, ["li.collection"] = { no_type } })
    )[1].title == "Untyped"
)
local header = node(nil, "", {
    ["h2.heading"] = { node(nil, "Bookmark collection") },
    ["blockquote.userstuff"] = { node(nil, "<p>Description</p>") },
    ["p.type"] = { node(nil, "(Open, Moderated)") },
})
local dashboard = {
    node({ href = "/collections/example/works" }, "Works (0)"),
    node({ href = "/collections/example/bookmarks" }, "Bookmarked Items (1,234)"),
}
require("htmlparser").parse = function()
    return node(nil, "", { ["div.primary.header.module"] = { header }, ["#dashboard a"] = dashboard })
end
require("ssl.https").request = function(req)
    req.sink("body")
    return 1, 200, {}
end
local details = Client:getCollectionInfo("example")
assert(
    details.success
        and details.collection.title == "Bookmark collection"
        and details.collection.work_count == 0
        and details.collection.bookmark_count == 1234
)
assert(details.collection.summary:find("Description", 1, true) and details.collection.type == "(Open, Moderated)")
assert(not Client:getCollectionInfo("../bad").success)
print("PASS: collection listing parsing, account links, status, counts and optional fields")
