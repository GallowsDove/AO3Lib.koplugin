dofile("tests/support/i18n.lua")
package.path = "./?.lua;../bookshelf.koplugin/?.lua;" .. package.path
local function stub(name, value)
    package.loaded[name] = value
end
stub("lib/bookshelf_i18n", {
    gettext = function(s)
        return s
    end,
})
local Filter = require("lib/bookshelf_filter")
local H = { restored_native = 0 }
function H.repository()
    local Repo = {}
    function Repo.applyFilter(records, filter)
        local out, compiled = {}, Filter.compile(filter)
        for _, book in ipairs(records) do
            if Filter.matches(book, compiled) then out[#out + 1] = book end
        end
        return out
    end
    stub("lib/bookshelf_book_repository", Repo)
    return Repo
end

function H.widget()
    local Widget = {}
    function Widget:_serializeDrillPath()
        local out = {}
        for _, entry in ipairs(self._drilldown_path) do
            out[#out + 1] = { kind = entry.kind, label = entry.label, whole = entry.whole }
        end
        return out
    end
    function Widget:_restoreDrillPath(entries)
        for _, entry in ipairs(entries or {}) do
            H.restored_native = H.restored_native + 1
            self._drilldown_path[#self._drilldown_path + 1] = entry
        end
    end
    function Widget:_fetchChipItems()
        return self._drilldown_path[#self._drilldown_path].payload.books
    end
    function Widget:_currentRegisteredSource()
        return { kind = "native" }
    end

    stub("lib/bookshelf_widget", Widget)
    return Widget
end
return H
