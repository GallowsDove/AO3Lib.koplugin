-- Taking a snapshot must not load optional features or initialize their data.
dofile("tests/support/i18n.lua")
package.loaded.gettext = function(s)
    return s
end
local Performance = require("ao3lib.ui.performance")
local report = Performance.report()
assert(report:find("Download history: Not loaded", 1, true))
assert(report:find("No searches yet", 1, true))
for _, name in ipairs({
    "library.epub",
    "library.history",
    "library.local_cache",
    "ao3.client",
    "bookshelf.sources",
    "bookshelf.search",
    "bookshelf.statistics",
    "updates.service",
}) do
    assert(not package.loaded["ao3lib." .. name], name)
end
local Library = require("ao3lib.library.local_cache")
assert(not Library.metrics().loaded)
Library.put({ "/books" }, { a = { id = 1 }, b = { id = 2 } })
assert(Performance.report():find("Library snapshot: 2 works", 1, true))
Library.remove({ "/books" }, 1)
assert(Performance.report():find("Library snapshot: 1 works", 1, true))
print("PASS: performance snapshots leave unused modules cold and refresh live counts")
