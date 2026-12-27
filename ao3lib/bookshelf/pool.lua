-- Local candidate pool and filter picker shared by Bookshelf cards.
local logger = require("ao3lib.core.logger")
local _ = require("gettext")
local M = {}
local source = { kind = "ao3_downloaded" }

-- Newer Bookshelf versions publish source changes independently of the
-- repository epoch. Older versions invalidate the repository directly.
function M.revision()
    local Repo = require("lib/bookshelf_book_repository")
    local Sources = require("lib/bookshelf_sources")
    local epoch = Repo.cacheEpoch and Repo.cacheEpoch() or 0
    local revision = Sources.revision and Sources.revision(source.kind) or 0
    return epoch .. ":" .. revision
end

function M.progressRevision(filter, unread_chapters)
    local unread = filter and filter.ao3_unread
    if unread_chapters or (type(unread) == "table" and next(unread)) then
        local History = require("ao3lib.library.history")
        return History.revision and History.revision() or 0
    end
end

-- Intersect with the local catalogue by path. Never query a paged source
-- (including when it is nested inside a shelf of shelves).
local function onShelf(books, chip)
    local Tabs = require("lib/bookshelf_tab_model")
    local Repo = require("lib/bookshelf_book_repository")
    local Sources = require("lib/bookshelf_sources")
    local paths = {}
    local function collect(tab, depth)
        if depth > 8 then return end
        if Tabs.isShelves(tab) then
            for __, child in ipairs(Tabs.childrenOf(tab.id)) do
                collect(child, depth + 1)
            end
            return
        end
        local src = tab.source or { kind = tab.id }
        if Sources.isPaged(src.kind) then return end
        local list
        if src.kind == "ao3_downloaded" or src.kind == "ao3_authors" or src.kind == "ao3_fandoms" then
            list = Repo.applyFilter(books, tab.filter)
        else
            if src.kind == "folder" then src = { kind = "folder_flat", id = src.id } end
            if src.kind == "all" then src = { kind = "library" } end
            local opts = { light_only = true }
            local total
            list, total = Repo.getBySource(src, tab.filter, tab.sort_priority, 0, 300, opts)
            if list and total and total > #list then
                list = Repo.getBySource(src, tab.filter, tab.sort_priority, 0, total, opts)
            end
        end
        for __, item in ipairs(list or {}) do
            if item.filepath then paths[item.filepath] = true end
            for __, path in ipairs(item.filepaths or {}) do
                paths[path] = true
            end
            for __, member in ipairs(item.books or {}) do
                if member.filepath then paths[member.filepath] = true end
            end
        end
    end
    collect(Tabs.getById(chip) or { id = chip }, 0)
    local result = {}
    for __, book in ipairs(books) do
        if paths[book.filepath] then result[#result + 1] = book end
    end
    return result
end

function M.books(chip, filter)
    local started = logger.isPerformance() and logger.nowMs()
    local Repo = require("lib/bookshelf_book_repository")
    local books = require("lib/bookshelf_sources").list(source.kind, source) or {}
    local listed = started and logger.nowMs()
    local total = started and #books
    if chip then books = onShelf(books, chip) end
    if not started then return Repo.applyFilter(books, filter) end
    local selected = logger.nowMs()
    local matches = Repo.applyFilter(books, filter)
    logger.perf(
        "widget pool: books=%d selected=%d matches=%d list_ms=%.2f shelf_ms=%.2f filter_ms=%.2f",
        total,
        #books,
        #matches,
        listed - started,
        selected - listed,
        logger.nowMs() - selected
    )
    return matches
end

function M.edit(ctx, dialog, filters, update, reopen)
    local UI = require("ui/uimanager")
    local Kit = require("lib/bookshelf_module_kit")
    local Filter = require("lib/bookshelf_filter")
    local function back()
        Kit.settingsReopen(ctx, dialog, reopen)
        if ctx.refresh then ctx.refresh() end
    end
    local function edit()
        local buttons = {}
        local function field(key, label)
            return {
                text = label .. " · " .. Filter.dimSummary(filters(), key, 16),
                callback = function()
                    local draft = { source = source, filter = require("util").tableDeepCopy(filters()) }
                    local Editor = require("lib/bookshelf_chip_editor")
                    local picker = Editor._pickMultiFilter
                    if Filter.dimKeys and #Filter.dimKeys(key) > 1 then picker = Editor._pickSetsFilter end
                    picker(Editor, draft, key, function()
                        update(draft.filter)
                        if ctx.menu and ctx.menu._reload then ctx.menu:_reload() end
                        edit()
                        if ctx.refresh then ctx.refresh() end
                    end)
                end,
            }
        end
        UI:close(dialog)
        buttons[1] = { field("statuses", _("Reading status")) }
        for i, dim in ipairs(require("ao3lib.bookshelf.fields").list()) do
            if i % 2 == 1 then buttons[#buttons + 1] = {} end
            local row = buttons[#buttons]
            row[#row + 1] = field(dim.key, dim.label)
        end
        buttons[#buttons + 1] = {
            {
                text = _("Clear filters"),
                callback = function()
                    update({})
                    back()
                end,
            },
            {
                text = _("Back"),
                callback = function()
                    back()
                end,
            },
        }
        dialog = require("ui/widget/buttondialog"):new(Kit.withClose({
            title = _("AO3 filters"),
            width_factor = 0.95,
            buttons = buttons,
        }))
        UI:show(dialog)
    end
    edit()
end

return M
