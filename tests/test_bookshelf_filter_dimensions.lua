local H = dofile("tests/support/bookshelf.lua")
local Filter = require("lib/bookshelf_filter")
local Repo = H.repository()
local native = {}
for key, fn in pairs(Filter) do
    native[key] = fn
end
function Repo.searchBooks()
    return {}
end
local function picker() end
Repo.distinctFilterValues, Repo.filterValueCounts = picker, picker

-- Run against the sibling branch when present, or emulate its public registry.
local real, Dimensions = pcall(require, "lib/bookshelf_filter_dimensions")
local specs = {}
if not real then
    Dimensions = {
        API = 1,
        register = function(key, spec)
            assert(not specs[key])
            specs[key] = spec
            return true
        end,
    }
    package.loaded["lib/bookshelf_filter_dimensions"] = Dimensions
end
local function spec(key)
    return real and Dimensions.get(key).spec or specs[key]
end

local function noop() end
package.loaded["ao3lib.ui.icons"] = { installBookshelf = noop }
for _, name in ipairs({ "tokens", "badges", "sources", "details" }) do
    package.loaded["ao3lib.bookshelf." .. name] = { install = noop }
end
package.loaded["ao3lib.bookshelf.modules"] = {}
local epub, history = 1, 1
package.loaded["ao3lib.library.epub"] = {
    revision = function()
        return epub
    end,
}
package.loaded["ao3lib.library.history"] = {
    revision = function()
        return history
    end,
    getProgress = function()
        return { total = 2, chapters_read = 1 }
    end,
}
local Integration = require("ao3lib.bookshelf.integration")
assert(Integration.install())
local authors = spec("ao3_authors")
assert(Integration.install() and spec("ao3_authors") == authors)
assert(not package.loaded["ao3lib.bookshelf.legacy_filters"])
for key, fn in pairs(native) do
    assert(Filter[key] == fn, key)
end
assert(Repo.distinctFilterValues == picker and Repo.filterValueCounts == picker)
for _, field in ipairs(require("ao3lib.bookshelf.fields").list()) do
    assert(spec(field.key).label() == field.label)
    local sets = spec(field.key).sets
    if field.tags then
        assert(table.concat(sets, ",") == "any,all,none")
    else
        assert(sets == nil)
    end
end

local book = {
    filepath = "/work.epub",
    _ao3_fields = { id = "1", chapters = "2/3", ao3_authors = { "Writer" }, ao3_tags = { "Slow Burn" } },
}
assert(authors.values(book)[1] == "Writer" and not authors.values({ filepath = "/work.pdf" }))
assert(authors.value_label(authors.normalize("Writer"), "Writer") == "Writer")
local unread = spec("ao3_unread")
assert(unread.values(book)[1] == "unread" and unread.value_label("unread") == "Has unread chapters")
local a, u = authors.revision(), unread.revision()
history = 2
assert(authors.revision() == a and unread.revision() ~= u)
u = unread.revision()
epub = 2
assert(authors.revision() ~= a and unread.revision() ~= u)
if real then
    local saved =
        { ao3_authors = { WRITER = true }, ao3_tags = { ["Slow Burn"] = true }, ao3_unread = { unread = true } }
    assert(Filter.matches(book, Filter.compile(saved)))
    assert(not Filter.matches(book, Filter.compile({ ao3_tags = { Other = true } })))
    assert(Filter.summary(saved) == "3 active")
    if #Filter.dimKeys("ao3_tags") == 3 then
        book._ao3_fields.ao3_tags = { "Slow Burn", "Fluff" }
        local picks = { ao3_tags_all = { ["slow burn"] = true, fluff = true }, ao3_tags_not = { angst = true } }
        assert(Filter.matches(book, Filter.compile(picks)))
        local exclude = Filter.compile({ ao3_tags_not = { angst = true } })
        assert(not Filter.matches({ filepath = "/other.pdf" }, exclude))
        assert(Filter.matches({ filepath = "/work.epub", _ao3_fields = { ao3_tags = {} } }, exclude))
        assert(Filter.dimSummary(saved, "ao3_tags") == "Slow Burn")
        picks.ao3_tags_not.fluff = true
        assert(not Filter.matches(book, Filter.compile(picks)))
    end
end
print("PASS: public Bookshelf filter registration, saved picks, labels and revisions")
