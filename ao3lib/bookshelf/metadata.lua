-- Offline, read-only metadata provider for Bookshelf. The EPUB establishes
-- identity; saved AO3 state contributes chapter progress only.
local Fields = require("ao3lib.library.fields")
local M = {}

-- EPUB lists belong to the work snapshot. Consumers treat them as read-only.
local function reuse(value, split)
    if type(value) == "table" then return value end
    if split then return Fields.cleanList(value, true) end
    return value and value ~= "" and { value } or {}
end

function M.fromWork(work)
    local list = work._ao3_lists_normalized and reuse or Fields.cleanList
    local authors = list(work.authors or work.author, true)
    if #authors == 0 then authors = { "Anonymous" } end
    local count, total = (work.chapters or ""):match("^(%d+)/([%d?]+)$")
    count, total = tonumber(count), tonumber(total)
    local completion = "unknown"
    if count then completion = total and count >= total and "complete" or "in_progress" end
    local series = {}
    for _, entry in ipairs(work.series or {}) do
        if entry.id then series[#series + 1] = tostring(entry.id) end
    end
    local result = {
        id = tostring(work.id),
        series_ids = series,
        title = work.title,
        wordcount = work.wordcount,
        chapters = work.chapters,
        ao3_authors = authors,
        ao3_categories = list(work.categories or work.category, true),
        ao3_ratings = list(work.rating),
        ao3_warnings = list(work.warnings),
        ao3_fandoms = list(work.fandoms),
        ao3_relationships = list(work.relationships),
        ao3_characters = list(work.characters),
        ao3_tags = list(work.tags),
        ao3_completion = { completion },
    }
    return result
end

-- Native Bookshelf records have no AO3 fields. Share one lookup across
-- tokens, filters and covers in this UI pass, including non-AO3 EPUBs.
-- Keep the most recent paths when a long scan fills the cache. Dropping
-- the entire table also evicts records just read for another dimension.
local MAX_PATHS = 128
local memo, paths, cursor, tick, revision = {}, {}, 1
local reused, fallback = 0, 0
function M.lookupCounts()
    return reused, fallback
end

local function lookup(filepath)
    local epub = require("ao3lib.library.epub")
    local ui = package.loaded["ui/uimanager"]
    local now = ui and ui.getTime and ui:getTime()
    if now and epub.revision then
        if tick ~= now or revision ~= epub.revision() then
            memo, paths, cursor, tick = {}, {}, 1, now
        elseif memo[filepath] ~= nil then
            return memo[filepath] or nil
        end
    end
    -- Avoid loading the source registry for standalone metadata consumers.
    local sources = package.loaded["ao3lib.bookshelf.sources"]
    local fields = sources and sources.catalogFields and sources.catalogFields(filepath)
    if fields then
        reused = reused + 1
    else
        fallback = fallback + 1
        local work = epub.read(filepath, nil, true)
        fields = work and M.fromWork(work)
    end
    if now and epub.revision then
        local oldest = paths[cursor]
        if oldest then memo[oldest] = nil end
        paths[cursor] = filepath
        cursor = cursor % MAX_PATHS + 1
        memo[filepath], revision = fields or false, epub.revision()
    end
    return fields
end

function M.get(filepath, need_unread, fields)
    fields = fields or lookup(filepath)
    if not fields or not need_unread then return fields end
    -- Reading progress changes independently of the EPUB.
    local result = require("ao3lib.core.table").shallowCopy(fields)
    local count = tonumber((fields.chapters or ""):match("^(%d+)/"))

    local saved = require("ao3lib.library.history").getProgress(fields.id, count)
    local unread
    if saved and saved.total then
        unread = saved.total - saved.chapters_read
    else
        -- Imported EPUBs have no chapter map. KOReader can still tell us
        -- whether the downloaded book was finished, without creating a sidecar.
        local ok, value = pcall(function()
            local DocSettings = require("docsettings")
            if DocSettings:hasSidecarFile(filepath) then
                local settings = DocSettings:open(filepath)
                local summary = settings:readSetting("summary")
                local status = type(summary) == "table" and summary.status
                local percent = tonumber(settings:readSetting("percent_finished"))
                if status == "complete" or (percent and percent >= 1) then return 0 end
                if percent then return count or 1 end
            elseif saved and saved.read then
                return 0
            else
                return count or 1
            end
        end)
        if ok then unread = value end
    end
    result.ao3_unread = { unread == nil and "unknown" or (unread > 0 and "unread" or "read") }
    result.unread_chapters = unread
    return result
end

return M
