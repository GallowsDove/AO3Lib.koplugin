-- Extend native Bookshelf results with matches spanning book and AO3 fields.
local Epub = require("ao3lib.library.epub")
local Fields = require("ao3lib.bookshelf.fields")
local Metadata = require("ao3lib.bookshelf.metadata")
local copy = require("ao3lib.core.table").shallowCopy
local M = {}

-- Bound retained text on large shelves. Keep the first entries when full
-- so a sequential scan cannot evict the entire cache on every keystroke.
local MAX_BYTES, MAX_BOOKS = 2 * 1024 * 1024, 4096
local cache, epoch, revision, skip_tags, skip_genres
local bytes, count = 0, 0

local hits, misses, searches, skipped = 0, 0, 0, 0
local last_ms, last_hits, last_misses, last_added, last_refreshed

function M.metrics()
    return {
        bytes = bytes,
        count = count,
        max_bytes = MAX_BYTES,
        max_books = MAX_BOOKS,
        hits = hits,
        misses = misses,
        searches = searches,
        skipped = skipped,
        enabled = cache ~= nil,
        last_ms = last_ms,
        last_refreshed = last_refreshed,
        last_hits = last_hits,
        last_misses = last_misses,
        last_added = last_added,
    }
end

local function result(repo, fp, data)
    local book = copy(repo.lightMetaFor(fp))
    book.filepath = fp
    book.title = book.title or data.title
    book.author = book.author or table.concat(data.ao3_authors or {}, ", ")
    book.authors = book.authors or data.ao3_authors
    book.filename = book.filename or fp:match("([^/]+)$")
    return book
end

local function nativeText(book, lower)
    local parts = { book.title or "", book.author or "", book.series_name or "", book.filename or "" }
    for __, author in ipairs(book.authors or {}) do
        parts[#parts + 1] = author
    end
    if not skip_genres then
        for __, genre in ipairs(book.genres or {}) do
            parts[#parts + 1] = genre
        end
    end
    return lower(table.concat(parts, " "))
end

local function ao3Text(data, fields, lower)
    local parts = {}
    for __, field in ipairs(fields) do
        if not field.no_search and (not skip_tags or not field.tags) then
            for __, value in ipairs(data[field.key] or {}) do
                parts[#parts + 1] = Fields.label(field.key, value)
            end
        end
    end
    return lower(table.concat(parts, " "))
end

-- Queries are split on whitespace, so each word can match either half.
local function matches(text, words)
    for __, word in ipairs(words) do
        if not text.native:find(word, 1, true) and not text.ao3:find(word, 1, true) then return false end
    end
    return true
end

local function discard(fp, text)
    cache[fp] = nil
    bytes, count = bytes - #text.native - #text.ao3, count - 1
end

local function lookup(repo, fp, fields, words, generation)
    local text = cache and cache[fp]
    if text and not Epub.isCurrent(fp) then
        discard(fp, text)
        text = nil
    end
    local ready = text and text.generation == generation and text.skip_genres == skip_genres
    if text then hits = hits + 1 end
    if ready and not matches(text, words) then return end

    local ok, data = pcall(Metadata.get, fp)
    if not ok or not data then return end
    local book = result(repo, fp, data)
    if not ready then
        local lower = repo._lower or string.lower
        if text then
            -- A Bookshelf metadata edit can change the native half only.
            -- Refresh lazily: limits and native hits can skip paths for several queries.
            discard(fp, text)
            last_refreshed = last_refreshed + 1
        else
            misses = misses + 1
            text = { ao3 = ao3Text(data, fields, lower) }
        end
        text.native, text.generation = nativeText(book, lower), generation
        text.skip_genres = skip_genres
        local size = #text.native + #text.ao3
        if cache and count < MAX_BOOKS and bytes + size <= MAX_BYTES then
            cache[fp] = text
            bytes, count = bytes + size, count + 1
        elseif cache then
            skipped = skipped + 1
        end
        if not matches(text, words) then return end
    end
    -- Results escape to Bookshelf. Detach borrowed authors only for matches.
    if book.authors == data.ao3_authors then book.authors = copy(book.authors) end
    return book
end

function M.append(repo, out, query, limit)
    local time = package.loaded["ui/time"]
    local started = time and time.now and time.to_ms and time.now()
    local catalog, fallback = Metadata.lookupCounts()
    local before, reused, built = #out, hits, misses
    skip_genres = require("lib/bookshelf_settings_store").read("search_include_genres") == false
    local mode = require("ao3lib.core.config"):readSetting("bookshelf_search_ao3_tags", "follow")
    local tags_off = mode == "never" or (mode ~= "always" and skip_genres)
    local paths = repo.getAllFilepaths()
    local now = repo.cacheEpoch and repo.cacheEpoch()
    -- List invalidations (including AO3 shelf publication) need not change
    -- searchable fields. Older Bookshelf versions expose only the wider epoch.
    local generation = repo.dataGeneration and repo.dataGeneration() or now
    local version = Epub.revision and Epub.revision()
    local reset = "none"
    if not now or not version or not Epub.isCurrent then
        reset = "disabled"
        cache, bytes, count = nil, 0, 0
    elseif not cache or revision ~= version or skip_tags ~= tags_off then
        reset = not cache and "cold" or (skip_tags ~= tags_off and "tags" or "epub")
        cache, bytes, count = {}, 0, 0
    elseif epoch ~= now then
        -- A directory walk can remove paths without changing dataGeneration.
        local present = {}
        for _, fp in ipairs(paths) do
            present[fp] = true
        end
        for fp, text in pairs(cache) do
            if not present[fp] then discard(fp, text) end
        end
    end
    epoch, skip_tags, last_refreshed = now, tags_off, 0

    local words, seen = {}, {}
    local lower = repo._lower or string.lower
    for word in lower(query):gmatch("%S+") do
        words[#words + 1] = word
    end
    for __, book in ipairs(out) do
        if book.filepath then seen[book.filepath] = true end
    end
    local fields = Fields.list()
    for __, fp in ipairs(paths) do
        if not seen[fp] and fp:lower():match("%.epub$") then
            local book = lookup(repo, fp, fields, words, generation)
            if book then
                seen[fp] = true
                out[#out + 1] = book
                if limit and #out >= limit then break end
            end
        end
    end
    -- Reading previously unseen EPUBs can advance the revision during this scan.
    if cache then revision = Epub.revision() end
    searches = searches + 1
    last_hits, last_misses, last_added = hits - reused, misses - built, #out - before
    last_ms = started and time.to_ms(time.now() - started)
    if last_ms then
        local used, reads = Metadata.lookupCounts()
        require("ao3lib.core.logger").perf(
            "bookshelf search: hits=%d misses=%d added=%d cached=%d bytes=%d elapsed_ms=%.2f catalog_hits=%d epub_reads=%d native_refreshes=%d reset=%s",
            last_hits,
            last_misses,
            last_added,
            count,
            bytes,
            last_ms,
            used - catalog,
            reads - fallback,
            last_refreshed,
            reset
        )
    end
end

return M
