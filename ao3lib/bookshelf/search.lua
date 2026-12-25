-- Extend native Bookshelf results with matches spanning book and AO3 fields.
local Epub = require("ao3lib.library.epub")
local Fields = require("ao3lib.bookshelf.fields")
local Metadata = require("ao3lib.bookshelf.metadata")
local copy = require("ao3lib.core.table").shallowCopy
local M = {}

-- Bound retained text on large shelves. Keep the first entries when full
-- so a sequential scan cannot evict the entire cache on every keystroke.
local MAX_BYTES, MAX_BOOKS = 2 * 1024 * 1024, 4096
local cache, epoch, revision, skip_tags
local bytes, count = 0, 0

local hits, misses, searches, skipped = 0, 0, 0, 0
local last_ms, last_hits, last_misses, last_added

function M.metrics()
    return {bytes=bytes, count=count, max_bytes=MAX_BYTES, max_books=MAX_BOOKS,
        hits=hits, misses=misses, searches=searches, skipped=skipped, enabled=cache~=nil,
        last_ms=last_ms, last_hits=last_hits, last_misses=last_misses, last_added=last_added}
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

local function searchable(book, data, fields, lower)
    local parts = {book.title or "", book.author or "", book.series_name or "", book.filename or ""}
    for __, author in ipairs(book.authors or {}) do parts[#parts+1] = author end
    if not skip_tags then
        for __, genre in ipairs(book.genres or {}) do parts[#parts+1] = genre end
    end
    for __, field in ipairs(fields) do
        if not field.no_search and (not skip_tags or not field.tags) then
            for __, value in ipairs(data[field.key] or {}) do
                parts[#parts+1] = Fields.label(field.key, value)
            end
        end
    end
    return lower(table.concat(parts, " "))
end

local function matches(text, words)
    for __, word in ipairs(words) do
        if not text:find(word, 1, true) then return false end
    end
    return true
end

local function lookup(repo, fp, fields, words)
    local text = cache and cache[fp]
    if text and Epub.isCurrent(fp) then
        hits = hits + 1
        if not matches(text, words) then return end
    elseif text then
        cache[fp] = nil
        bytes, count = bytes - #text, count - 1
        text = nil
    end

    local ok, data = pcall(Metadata.get, fp)
    if not ok or not data then return end
    local book = result(repo, fp, data)
    if not text then
        misses = misses + 1
        text = searchable(book, data, fields, repo._lower or string.lower)
        if cache and count < MAX_BOOKS and bytes + #text <= MAX_BYTES then
            cache[fp] = text
            bytes, count = bytes + #text, count + 1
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
    local tags_off = require("lib/bookshelf_settings_store").read("search_include_genres") == false
    local now = repo.cacheEpoch and repo.cacheEpoch()
    local version = Epub.revision and Epub.revision()
    if not now or not version or not Epub.isCurrent then
        cache, bytes, count = nil, 0, 0
    elseif not cache or epoch ~= now or revision ~= version or skip_tags ~= tags_off then
        cache, bytes, count = {}, 0, 0
    end
    epoch, skip_tags = now, tags_off

    local words, seen = {}, {}
    local lower = repo._lower or string.lower
    for word in lower(query):gmatch("%S+") do words[#words+1] = word end
    for __, book in ipairs(out) do if book.filepath then seen[book.filepath] = true end end
    local fields = Fields.list()
    for __, fp in ipairs(repo.getAllFilepaths()) do
        if not seen[fp] and fp:lower():match("%.epub$") then
            local book = lookup(repo, fp, fields, words)
            if book then
                seen[fp] = true
                out[#out+1] = book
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
        require("ao3lib.core.logger").perf("bookshelf search: hits=%d misses=%d added=%d cached=%d bytes=%d elapsed_ms=%.2f catalog_hits=%d epub_reads=%d",
            last_hits, last_misses, last_added, count, bytes, last_ms, used-catalog, reads-fallback)
    end
end

return M
