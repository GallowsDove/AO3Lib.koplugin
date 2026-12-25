dofile("tests/support/network.lua")
local node = dofile("tests/support/html.lua").node
local Parser = require("ao3lib.ao3.work_parser")
local title = node({ href = "/works/123" }, " <em>Salt &amp; Sea</em> ")
local authors = { node({ href = "/users/Writer/pseuds/A" }, "A"), node(nil, "B") }
local gifts = { node(nil, "One"), node(nil, "Two") }
local function group(selector, name)
    return node(nil, "", { [selector] = { node(nil, name) } })
end
local count = node(nil, "<a>1,234</a>")
local listing = Parser.parseWorkElement(node(nil, "", {
    ["h4.heading > a"] = { title },
    [".heading > a[rel='author']"] = authors,
    [".heading > a[href$='/gifts']"] = gifts,
    [".tags > .relationships"] = { group("a", "A &amp; B"), group("a", "C/D") },
    [".tags > .characters"] = { group("a", "A") },
    [".fandoms"] = { group("a", "Sea") },
    ["dd.bookmarks"] = { count },
}))
local detail = Parser.parseWorkPage(node(nil, "", {
    ["#workskin .title"] = { title },
    [".title"] = { title },
    ["a[rel='author']"] = authors,
    [".associations > li > a[href$='/gifts']"] = gifts,
    [".relationship > ul"] = { node(nil, "", { ["li > a"] = { node(nil, "A &amp; B"), node(nil, "C/D") } }) },
    [".character > ul"] = { group("li > a", "A") },
    [".fandom > ul"] = { group("li > a", "Sea") },
    ["dd.bookmarks > a"] = { count },
}))
for _, work in ipairs({ listing, detail }) do
    assert(work.title == "Salt & Sea" and work.author == "A, B")
    assert(#work.author_accounts == 1 and work.author_accounts[1] == "Writer")
    assert(work.gifted_to == "One, Two" and work.bookmarks == "1,234" and work.hits == "0")
    assert(work.characters[1] == "A" and work.fandoms[1] == "Sea")
    assert(work.relationships[1] == "A & B" and work.relationships[2] == "C/D")
end
local empty = Parser.parseWorkElement(node(nil, "", { ["h4.heading > a"] = { title } }))
assert(empty.author == nil and empty.gifted_to == nil and empty.chapters == "N/A")
empty = Parser.parseWorkPage(node(nil, "", { ["#workskin .title"] = { title } }))
assert(empty.author == "" and empty.gifted_to == "" and empty.chapters == "Unknown chapters")
print("PASS: shared work metadata and page-specific selectors and defaults")
