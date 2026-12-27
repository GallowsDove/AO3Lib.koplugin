-- Runtime extension owned by AO3Lib. Bookshelf files stay untouched.
local Metadata = require("ao3lib.bookshelf.metadata")
local Fields = require("ao3lib.bookshelf.fields")
local M = {}

local function metadata(fp, unread, fields)
    if type(fp) ~= "string" or not fp:lower():match("%.epub$") then return nil end
    local ok, data = pcall(Metadata.get, fp, unread, fields)
    if ok and type(data) == "table" then return data end
end

local function dimension(field)
    local key = field.key
    local unread = key == "ao3_unread"
    -- Compare case-insensitively as before, but keep AO3 spelling for display.
    -- Only retain labels for the current UI pass, even on large tag lists.
    local labels, tick = {}, nil
    return {
        sets = field.tags and { "any", "all", "none" } or nil,
        label = function()
            return field.label
        end,
        values = function(book)
            local data = metadata(book.filepath, unread, book._ao3_fields)
            return data and data[key]
        end,
        normalize = function(value)
            local ui = package.loaded["ui/uimanager"]
            local now = ui and ui.getTime and ui:getTime()
            if now ~= tick then
                labels, tick = {}, now
            end
            local normalized = value:lower()
            if normalized ~= value then labels[normalized] = value end
            return normalized
        end,
        value_label = function(value)
            return Fields.label(key, labels[value] or value)
        end,
        revision = function()
            local Epub = require("ao3lib.library.epub")
            local revision = Epub.revision and Epub.revision() or 0
            if not unread then return revision end
            local History = require("ao3lib.library.history")
            return revision .. ":" .. (History.revision and History.revision() or 0)
        end,
    }
end

local function installFilters(Filter, Repo)
    local ok, Dimensions = pcall(require, "lib/bookshelf_filter_dimensions")
    if not ok or Dimensions.API ~= 1 or type(Dimensions.register) ~= "function" then
        -- Fallback for older Bookshelf releases. Remove together with legacy_filters.lua.
        return require("ao3lib.bookshelf.legacy_filters").install(Filter, Repo, metadata)
    end
    for _, field in ipairs(Fields.list()) do
        if not Dimensions.register(field.key, dimension(field)) then return false end
    end
    return true
end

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
    if type(Repo.searchBooks) ~= "function" or not installFilters(Filter, Repo) then return false end
    local searchBooks = Repo.searchBooks
    Repo.searchBooks = function(query, limit)
        local out = searchBooks(query, limit) or {}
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
