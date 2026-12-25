-- Runtime extension owned by AO3Lib. Bookshelf files stay untouched.
local T = require("ffi/util").template
local logger = require("ao3lib.core.logger")
local Metadata = require("ao3lib.bookshelf.metadata")
local _ = require("gettext")
local M = {}
local Fields = require("ao3lib.bookshelf.fields")
local KEYS = {}
for __, field in ipairs(Fields.list()) do
    KEYS[#KEYS + 1] = field.key
end
local function active(value)
    return type(value) == "table" and next(value) ~= nil
end
local function isDimension(key)
    for __, candidate in ipairs(KEYS) do
        if candidate == key then return true end
    end
    return false
end
local label = Fields.label
local function metadata(fp, unread, fields)
    if type(fp) ~= "string" or not fp:lower():match("%.epub$") then return nil end
    local ok, data = pcall(Metadata.get, fp, unread, fields)
    if ok and type(data) == "table" then return data end
end
local copy = require("ao3lib.core.table").shallowCopy

function M.install()
    require("ao3lib.ui.icons").installBookshelf()
    require("ao3lib.bookshelf.badges").install()
    require("ao3lib.bookshelf.tokens").install()
    local ok_filter, Filter = pcall(require, "lib/bookshelf_filter")
    local ok_repo, Repo = pcall(require, "lib/bookshelf_book_repository")
    if not ok_filter or not ok_repo then return false end
    require("ao3lib.bookshelf.sources").install(Repo)
    if Filter._fanfic_bookshelf_installed then
        require("ao3lib.bookshelf.details").install(Repo)
        return true
    end
    -- Feature detection keeps older Bookshelf versions usable.
    for __, name in ipairs({ "dimensions", "isActive", "signature", "compile", "matches", "summary", "dimSummary" }) do
        if type(Filter[name]) ~= "function" then return false end
    end
    for __, name in ipairs({
        "getAllFilepaths",
        "lightMetaFor",
        "applyFilter",
        "searchBooks",
        "distinctFilterValues",
        "filterValueCounts",
    }) do
        if type(Repo[name]) ~= "function" then return false end
    end
    local original = copy(Filter)
    local repo_original = copy(Repo)

    Filter.dimensions = function(...)
        local dims = original.dimensions(...)
        for __, field in ipairs(Fields.list()) do
            dims[#dims + 1] = { key = field.key, label = field.label, kind = "multi" }
        end
        return dims
    end
    Filter.isActive = function(filter)
        if original.isActive(filter) then return true end
        for __, key in ipairs(KEYS) do
            if active(filter and filter[key]) then return true end
        end
        return false
    end
    Filter.signature = function(filter)
        local parts = { original.signature(filter) }
        for __, key in ipairs(KEYS) do
            if active(filter and filter[key]) then
                local values = {}
                for value in pairs(filter[key]) do
                    values[#values + 1] = tostring(value)
                end
                table.sort(values)
                parts[#parts + 1] = key
                for __, value in ipairs(values) do
                    parts[#parts + 1] = #value .. ":" .. value
                end
            end
        end
        if #parts > 1 then
            local Epub = require("ao3lib.library.epub")
            parts[#parts + 1] = "ao3_metadata:" .. tostring(Epub.revision and Epub.revision() or 0)
        end
        if active(filter and filter.ao3_unread) then
            local History = require("ao3lib.library.history")
            parts[#parts + 1] = "ao3_revision:" .. tostring(History.revision and History.revision() or 0)
        end
        return table.concat(parts, "|")
    end
    Filter.compile = function(filter, opts)
        local compiled = original.compile(filter, opts)
        for __, key in ipairs(KEYS) do
            if active(filter and filter[key]) then
                compiled._fanfic_ao3 = compiled._fanfic_ao3 or {}
                local selected = {}
                for value in pairs(filter[key]) do
                    selected[tostring(value):lower()] = true
                end
                compiled._fanfic_ao3[key] = selected
            end
        end
        return compiled
    end
    Filter.matches = function(book, compiled)
        if not original.matches(book, compiled) then return false end
        local picks = compiled and compiled._fanfic_ao3
        if not picks then return true end
        local data = metadata(book.filepath, picks.ao3_unread ~= nil, book._ao3_fields)
        if not data then return false end
        for key, selected in pairs(picks) do
            local hit = false
            for __, value in ipairs(data[key] or {}) do
                if selected[tostring(value):lower()] then
                    hit = true
                    break
                end
            end
            if not hit then return false end
        end
        return true
    end
    Filter.dimSummary = function(filter, key, max_chars)
        if not isDimension(key) then return original.dimSummary(filter, key, max_chars) end
        local display = copy(filter)
        display[key] = {}
        for value in pairs(type(filter and filter[key]) == "table" and filter[key] or {}) do
            display[key][label(key, value)] = true
        end
        return original.dimSummary(display, key, max_chars)
    end
    Filter.summary = function(filter)
        local core, n = copy(filter), 0
        for __, key in ipairs(KEYS) do
            if active(core[key]) then n = n + 1 end
            core[key] = nil
        end
        if n == 0 then return original.summary(filter) end
        n = n + (tonumber(original.summary(core):match("%d+")) or 0)
        return T(_("%1 active"), n)
    end

    local function records(source)
        local kind = type(source) == "table" and source.kind
        if kind then
            local ok, Sources = pcall(require, "lib/bookshelf_sources")
            if ok and Sources.get(kind) then
                if Sources.isPaged(kind) then return {} end -- Never fetch remote catalogues.
                return Sources.list(kind, source) or {}
            end
        end
        local out = {}
        for __, fp in ipairs(Repo.getAllFilepaths()) do
            out[#out + 1] = copy(Repo.lightMetaFor(fp) or { filepath = fp })
        end
        return out
    end
    local function counts(dim, filter, source)
        local started = logger.isPerformance() and logger.nowMs()
        local reused, fallback = Metadata.lookupCounts()
        local candidates = records(source)
        local listed = started and logger.nowMs()
        if filter and Filter.isActive(filter) then candidates = Repo.applyFilter(candidates, filter) end
        local filtered = started and logger.nowMs()
        local out, seen = {}, {}
        for __, book in ipairs(candidates) do
            if book.filepath and not seen[book.filepath] then
                seen[book.filepath] = true
                local data = metadata(book.filepath, dim == "ao3_unread", book._ao3_fields)
                local counted = {}
                for __, value in ipairs(data and data[dim] or {}) do
                    if not counted[value] then
                        out[value] = (out[value] or 0) + 1
                        counted[value] = true
                    end
                end
            end
        end
        if started then
            local hits, reads = Metadata.lookupCounts()
            logger.perf(
                "filter counts: dimension=%s candidates=%d list_ms=%.2f filter_ms=%.2f count_ms=%.2f catalog_hits=%d epub_reads=%d",
                dim,
                #candidates,
                listed - started,
                filtered - listed,
                logger.nowMs() - filtered,
                hits - reused,
                reads - fallback
            )
        end
        return out
    end
    Repo.distinctFilterValues = function(dim, source)
        if not isDimension(dim) then return repo_original.distinctFilterValues(dim, source) end
        local values = counts(dim, nil, source)
        local started = logger.isPerformance() and logger.nowMs()
        local choices = {}
        for value, count in pairs(values) do
            local display = label(dim, value)
            choices[#choices + 1] = { value = value, label = display, count = count, sort_key = display:lower() }
        end
        table.sort(choices, function(a, b)
            return a.sort_key < b.sort_key
        end)
        for _, choice in ipairs(choices) do
            choice.sort_key = nil
        end
        if started then
            logger.perf(
                "filter choices: dimension=%s values=%d label_sort_ms=%.2f",
                dim,
                #choices,
                logger.nowMs() - started
            )
        end
        return choices
    end
    Repo.filterValueCounts = function(dim, filter, source)
        if not isDimension(dim) then return repo_original.filterValueCounts(dim, filter, source) end
        local reduced = copy(filter)
        reduced[dim] = nil
        if not Filter.isActive(reduced) then return nil end
        return counts(dim, reduced, source)
    end
    Repo.searchBooks = function(query, limit)
        local out = repo_original.searchBooks(query, limit) or {}
        if not query or not query:find("%S") or (limit and #out >= limit) then return out end
        require("ao3lib.bookshelf.search").append(Repo, out, query, limit)
        return out
    end
    local ok_modules, Modules = pcall(require, "lib/bookshelf_start_menu_modules")
    if ok_modules and type(Modules.register) == "function" then
        for __, card in pairs(require("ao3lib.bookshelf.modules")) do
            Modules.register(card.key, card)
        end
    end
    Filter._fanfic_bookshelf_installed = true
    require("ao3lib.bookshelf.details").install(Repo)
    return true
end

return M
