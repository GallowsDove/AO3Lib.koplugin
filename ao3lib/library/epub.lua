-- Identify native AO3 downloads by the original-work link in their preface.
-- Never infer identity from filenames, arbitrary body links, or history.
local logger = require("ao3lib.core.logger")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local shallowCopy = require("ao3lib.core.table").shallowCopy
local Fields = require("ao3lib.library.fields")
local Roots = require("ao3lib.library.roots")
local M = {}
local cache, cache_path, migrating, flush_scheduled, cache_dirty
local cache_revision, cache_worker = 0, nil
local MAX_TEXT = 4 * 1024 * 1024
local METADATA_VERSION = 4

local function attr(tag, name)
    name = name:gsub("%-", "%%-")
    return tag:match("%s" .. name .. '%s*=%s*"([^"]*)"') or tag:match("%s" .. name .. "%s*=%s*'([^']*)'")
end

local function text(s)
    local entities = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }
    s = (s or ""):gsub("<[^>]*>", "")
    s = s:gsub("&([^;]+);", function(e)
        if entities[e] then return entities[e] end
        local code = e:match("^#(%d+)$")
        local hex = e:match("^#[xX](%x+)$")
        code = tonumber(code) or (hex and tonumber(hex, 16))
        if code and code > 0 and code <= 0x10ffff and not (code >= 0xd800 and code <= 0xdfff) then
            return util.unicodeCodepointToUtf8(code)
        end
        return "&" .. e .. ";"
    end)
    return util.trim(s:gsub("%s+", " "))
end

local function workId(url)
    local host, id, tail = url:match("^https?://([^/]+)/works/(%d+)(.*)$")
    if host ~= "archiveofourown.org" and host ~= "www.archiveofourown.org" then return end
    if id:match("^0+$") then return end
    if tail == "" or tail:match("^[/#?]") then return id end
end

-- The message precedes the metadata and author-supplied summary/notes.
-- Restricting detection to it avoids mistaking a linked recommendation for
-- the identity of the containing book.
function M.fromPreface(html)
    if type(html) ~= "string" then return end
    html = html:gsub("<!%-%-.-%-%->", "")
    local start
    for pos, tag, finish in html:gmatch("()<div(%s[^>]-)>()") do
        if attr(tag, "id") == "preface" then
            start = finish
            break
        end
    end
    if not start then return end
    local preface = html:sub(start)
    local boundary = preface:find("<div[%s>]") or preface:find("</div%s*>") or (#preface + 1)
    local header = preface:sub(1, boundary - 1)
    local id
    for attrs, content in header:gmatch("<p(%s[^>]-)>(.-)</p%s*>") do
        if (" " .. (attr(attrs, "class") or "") .. " "):find("%smessage%s") then
            for tag in content:gmatch("<a(%s[^>]-)>") do
                local candidate = workId(text(attr(tag, "href")))
                if candidate then
                    if id and id ~= candidate then return end
                    id = candidate
                end
            end
        end
    end
    if not id then return end
    return id, preface
end

local function values(html)
    local out = {}
    for content in html:gmatch("<a[^>]*>(.-)</a%s*>") do
        out[#out + 1] = text(content)
    end
    if #out == 0 and text(html) ~= "" then out[1] = text(html) end
    return out
end

function M.seriesFromHTML(html)
    local out, seen, previous = {}, {}, 1
    for start, attrs, label, finish in html:gmatch("()<a(%s[^>]-)>(.-)</a%s*>()") do
        local href = text(attr(attrs, "href"))
        local path = href:match("^https?://archiveofourown%.org(/.*)$")
            or href:match("^https?://www%.archiveofourown%.org(/.*)$")
            or (href:sub(1, 1) == "/" and href)
        local id, tail = (path or ""):match("^/series/(%d+)(.*)$")
        local title = text(label)
        if id and not id:match("^0+$") and (tail == "" or tail:match("^[/#?]")) and title ~= "" and not seen[id] then
            local prefix = text(html:sub(previous, start - 1))
            out[#out + 1] = { id = tonumber(id), title = title, position = prefix:match("Part%s+([%d%.]+)%s+of%s*$") }
            seen[id] = true
        end
        previous = finish
    end
    return out
end

local function metadata(id, preface, opf)
    local function dc(name)
        return text(opf:match("<dc:" .. name .. "[^>]*>(.-)</dc:" .. name .. "%s*>"))
    end
    local work = {
        id = id,
        title = dc("title"),
        author = dc("creator"),
        summary = dc("description"),
        language = dc("language"),
        fandoms = {},
        warnings = {},
        relationships = {},
        characters = {},
        tags = {},
        series = {},
        chapter_data = {},
        chapters = "?/?",
    }
    -- Private provenance only. Bookshelf maps an explicit allowlist of fields.
    for tag in opf:gmatch("<meta(%s[^>]-)>") do
        if attr(tag, "name") == "ao3lib:html-conversion" and attr(tag, "content") == "1" then
            work._ao3_html_conversion = true
        end
    end
    -- Recognize files made by the initial fallback before markers existed.
    -- Require its distinctive package, source, custom stats and content path.
    if not work._ao3_html_conversion then
        local uid = opf:match('<dc:identifier%s+id="work%-id"%s*>(.-)</dc:identifier%s*>')
        local source = dc("source")
        if
            uid == "https://archiveofourown.org/works/" .. id
            and source == uid
            and opf:find('unique-identifier="work-id"', 1, true)
            and opf:find('name="ao3:chapters"', 1, true)
            and (opf:find('href="work.xhtml"', 1, true) or opf:find('href="work_split_000.xhtml"', 1, true))
        then
            work._ao3_html_conversion = true
        end
    end
    local creators = {}
    for creator in opf:gmatch("<dc:creator[^>]*>(.-)</dc:creator%s*>") do
        creators[#creators + 1] = text(creator)
    end
    work.author = table.concat(creators, ", ")
    work.authors = creators
    local fields = {
        fandom = "fandoms",
        fandoms = "fandoms",
        ["archive warning"] = "warnings",
        ["archive warnings"] = "warnings",
        relationship = "relationships",
        relationships = "relationships",
        character = "characters",
        characters = "characters",
        ["additional tags"] = "tags",
    }
    for label, content in preface:gmatch("<dt[^>]*>(.-)</dt%s*>%s*<dd[^>]*>(.-)</dd%s*>") do
        label = text(label):lower():gsub(":$", "")
        if fields[label] then
            work[fields[label]] = values(content)
        elseif label == "series" then
            work.series = M.seriesFromHTML(content)
        elseif label == "rating" then
            work.rating = text(content)
        elseif label == "category" or label == "categories" then
            work.categories = {}
            for _, category in ipairs(values(content)) do
                for value in category:gmatch("[^,%s]+") do
                    work.categories[#work.categories + 1] = value
                end
            end
            work.category = table.concat(work.categories, ", ")
        elseif label == "language" then
            work.language = text(content)
        elseif label == "stats" then
            local stats = text(content)
            work.published = stats:match("Published:%s*(%d%d%d%d%-%d%d%-%d%d)")
            work.updated = stats:match("Updated:%s*(%d%d%d%d%-%d%d%-%d%d)")
                or stats:match("Completed:%s*(%d%d%d%d%-%d%d%-%d%d)")
            work.wordcount = stats:match("Words:%s*([%d,]+)")
            work.chapters = (stats:match("Chapters:%s*(%d+%s*/%s*[%d?]+)") or "?/?"):gsub("%s", "")
        end
    end
    local count, total = work.chapters:match("^(%d+)/(%d+)$")
    work.iswip = count and total and tonumber(count) >= tonumber(total) and "Complete" or "Work in Progress"
    Fields.normalizeEpub(work)
    return work
end

local function decodePath(path)
    return (path:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

local function resolve(dir, href)
    local parts = {}
    href = decodePath(href:gsub("#.*$", ""))
    if href:find(":", 1, true) or href:sub(1, 1) == "/" then return end
    for part in (dir .. "/" .. href):gmatch("[^/]+") do
        if part == ".." then
            if #parts == 0 then return end
            table.remove(parts)
        elseif part ~= "." then
            parts[#parts + 1] = part
        end
    end
    return table.concat(parts, "/")
end

-- Read only the container, package, and up to eight opening spine documents.
function M.scanReader(rd)
    local function read(path)
        local e = path and rd.entries[path]
        if not e or (tonumber(e.size) or 0) > MAX_TEXT then return end
        local s = rd:extractToMemory(path)
        if rd.err then error(rd.err) end
        if type(s) == "string" and #s <= MAX_TEXT then return s end
    end
    local container = read("META-INF/container.xml")
    if not container then return end
    local package_path
    for tag in container:gmatch("<rootfile(%s[^>]-)>") do
        package_path = attr(tag, "full-path")
        if package_path then break end
    end
    if not package_path then return end
    package_path = decodePath(text(package_path))
    local opf = read(package_path)
    if not opf then return end
    local dir = package_path:match("^(.*)/[^/]+$") or ""
    local items = {}
    for tag in opf:gmatch("<item(%s[^>]-)>") do
        local id, href = attr(tag, "id"), attr(tag, "href")
        local media = attr(tag, "media-type")
        if id and href and (media == "application/xhtml+xml" or media == "text/html") then
            items[id] = resolve(dir, text(href))
        end
    end
    local checked = 0
    for tag in opf:gmatch("<itemref(%s[^>]-)>") do
        local path = items[attr(tag, "idref")]
        if path then
            checked = checked + 1
            if checked > 8 then break end
            local html = read(path)
            local id, preface = M.fromPreface(html)
            if id then return metadata(id, preface, opf) end
        end
    end
end

-- Snapshot process totals so overlapping measurements never reset one another.
local checks, stats, check_ms, copies, copy_ms, scans, scan_ms = 0, 0, 0, 0, 0, 0, 0
local views, view_ms = 0, 0
function M.profile(scope)
    if not logger.isPerformance() then return end
    local v, elapsed = views, view_ms
    local c, s, t, n, d, a, r = checks, stats, check_ms, copies, copy_ms, scans, scan_ms
    return function()
        logger.perf(
            "epub: scope=%s checks=%d stats=%d validation_ms=%.2f copies=%d copy_ms=%.2f scans=%d scan_ms=%.2f views=%d view_ms=%.2f",
            scope,
            checks - c,
            stats - s,
            check_ms - t,
            copies - n,
            copy_ms - d,
            scans - a,
            scan_ms - r,
            views - v,
            view_ms - elapsed
        )
    end
end

local function scan(path)
    local started = logger.isPerformance() and logger.nowMs()
    local rd
    local ok, result = pcall(function()
        rd = require("ffi/archiver").Reader:new()
        if not rd:open(path) then error("Could not open EPUB archive") end
        local count = 0
        for _ in rd:iterate() do
            count = count + 1
            if count > 10000 then return end
        end
        if rd.err then error(rd.err) end
        return M.scanReader(rd)
    end)
    if rd then pcall(function()
        rd:close()
    end) end
    if started then
        scans, scan_ms = scans + 1, scan_ms + logger.nowMs() - started
    end
    return ok and result or nil, ok
end

local function scheduleFlush()
    if flush_scheduled or cache_worker or not cache_dirty then return end
    flush_scheduled = true
    require("ui/uimanager"):scheduleIn(1, M.flushAsync)
end

local function getCache()
    if cache then return cache end
    local started = logger.isPerformance() and logger.nowMs()
    local heap = started and collectgarbage("count")
    local ok, value, format, normalized = pcall(function()
        cache_path = require("datastorage"):getDataDir() .. "/cache/ao3_epubs.bin"
        return require("ao3lib.library.epub_store").read(cache_path)
    end)
    if not ok then logger.warn("AO3 EPUB cache load failed:", value) end
    cache = ok and value or {}
    migrating = format == "lua" or (normalized or 0) > 0
    if migrating then
        cache_dirty = true
        scheduleFlush()
    end
    if started then
        local elapsed, delta = logger.nowMs() - started, collectgarbage("count") - heap
        local counts = M.metrics()
        local source = cache_path and (format == "lua" and cache_path:gsub("%.bin$", ".lua") or cache_path)
        local bytes = source and lfs.attributes(source, "size")
        logger.perf(
            "epub load: ok=%s bytes=%d works=%d other=%d load_ms=%.2f heap_delta_kib=%.1f format=%s normalized=%d",
            tostring(ok),
            tonumber(bytes) or 0,
            counts.works,
            counts.other,
            elapsed,
            delta,
            format or "error",
            normalized or 0
        )
    end
    return cache
end

local function stage()
    local path, err = require("ao3lib.core.tempfile").reserve(cache_path .. ".ao3-")
    if not path then logger.warn("AO3 EPUB cache staging failed:", err) end
    return path
end

local function publish(path)
    local moved, err = os.rename(path, cache_path)
    if moved then
        cache_dirty, migrating = false, false
    else
        logger.warn("AO3 EPUB cache publish failed:", err)
    end
    return moved ~= nil and moved ~= false
end

-- Explicit checkpoints remain synchronous and supersede any worker snapshot.
function M.flush()
    if flush_scheduled then
        local UI = require("ui/uimanager")
        if UI.unschedule then UI:unschedule(M.flushAsync) end
    end
    flush_scheduled = false
    cache_revision = cache_revision + 1
    if cache_dirty and cache_path then
        local started = logger.isPerformance() and logger.nowMs()
        local path = stage()
        if not path then return end
        local ok, err = pcall(require("ao3lib.library.epub_store").write, path, cache, migrating)
        if not ok then logger.warn("AO3 EPUB cache checkpoint failed:", err) end
        local saved = ok and publish(path)
        if not saved then os.remove(path) end
        if started then
            logger.perf("epub checkpoint: ok=%s elapsed_ms=%.2f", tostring(saved), logger.nowMs() - started)
        end
    end
end

-- Fork a snapshot to serialize off the UI thread. The parent alone publishes
-- a current snapshot, so a late worker can never overwrite a newer cache.
function M.flushAsync()
    if flush_scheduled then
        local UI = require("ui/uimanager")
        if UI.unschedule then UI:unschedule(M.flushAsync) end
    end
    flush_scheduled = false
    if not cache_dirty or not cache_path or cache_worker then return end
    local ok, Background = pcall(require, "ao3lib.ao3.background")
    if not ok or not Background.available() then return M.flush() end
    local staging = stage()
    if not staging then return end
    local revision = cache_revision
    cache_worker = true
    Background.run(function()
        return require("ao3lib.library.epub_store").write(staging, cache, migrating)
    end, function(value, why)
        cache_worker = nil
        if value and revision == cache_revision then
            publish(staging)
        elseif not value then
            logger.warn("AO3 EPUB cache worker failed:", why)
        end
        os.remove(staging)
        if cache_dirty and revision ~= cache_revision then scheduleFlush() end
    end)
end

function M.invalidate(path, defer)
    local entries = getCache()
    if entries[path] ~= nil then
        entries[path] = nil
        cache_dirty = true
        cache_revision = cache_revision + 1
        if defer then
            if not flush_scheduled then scheduleFlush() end
        else
            M.flush()
        end
    end
end
-- Internal read-only consumers can share nested metadata. Keep path and
-- filename title overrides on a private top-level table in both modes.
local function copyWork(entry, borrow)
    local started = logger.isPerformance() and logger.nowMs()
    if borrow then
        local work = shallowCopy(entry.work)
        if started then
            views, view_ms = views + 1, view_ms + logger.nowMs() - started
        end
        return work
    end
    local work = util.tableDeepCopy(entry.work)
    if started then
        copies, copy_ms = copies + 1, copy_ms + logger.nowMs() - started
    end
    return work
end

-- Return indexed works without checking the filesystem. Callers validate in a
-- worker so temporarily inaccessible storage does not erase the index.
-- Include older positive entries as seeds: the worker re-inspects their EPUBs
-- when cached() rejects the old metadata version, without a directory rescan.
function M.indexWorks(roots)
    local started = logger.isPerformance() and logger.nowMs()
    local report = M.profile("index")
    local out, normalized = {}, Roots.normalize(roots)
    for path, entry in pairs(getCache()) do
        if
            type(entry) == "table"
            and type(entry.work) == "table"
            and entry.work.id
            and Roots.contains(normalized, path)
        then
            local work = copyWork(entry)
            work.path = path
            out[tostring(work.id)] = work
        end
    end
    if report then report() end
    if started then logger.perf("epub indexWorks: elapsed_ms=%.2f", logger.nowMs() - started) end
    return out
end

local function current(path, entry, stat)
    local started = logger.isPerformance() and logger.nowMs()
    if started and not stat then stats = stats + 1 end
    stat = stat or lfs.attributes(path)
    local valid = stat
        and stat.mode == "file"
        and entry
        and (not entry.work or entry.metadata_version == METADATA_VERSION)
        and entry.size == stat.size
        and entry.mtime == stat.modification
        and entry.change == stat.change
    if started then
        checks, check_ms = checks + 1, check_ms + logger.nowMs() - started
    end
    return valid
end
-- Shelf workers validate each candidate with cached() as they build records.
-- Keep only paths here so a large library needs no second copy of every work.
function M.candidatePaths(roots)
    local started = logger.isPerformance() and logger.nowMs()
    local out, normalized = {}, Roots.normalize(roots)
    for path, entry in pairs(getCache()) do
        if
            type(entry) == "table"
            and entry.work
            and entry.metadata_version == METADATA_VERSION
            and Roots.contains(normalized, path)
        then
            out[#out + 1] = path
        end
    end
    if started then logger.perf("epub candidatePaths: elapsed_ms=%.2f", logger.nowMs() - started) end
    return out
end
-- Pin only immutable strings already resident before a shelf worker forks.
-- A later cache invalidation cannot change how the parent decodes its result.
function M.cachedSummaries()
    local summaries = {}
    for path, entry in pairs(cache or {}) do
        if entry.work and type(entry.work.summary) == "string" then summaries[path] = entry.work.summary end
    end
    return summaries
end

local function result(path, entry, borrow)
    if not entry or not entry.work then return end
    local work = copyWork(entry, borrow)
    work.path = path
    if work.title == "" then work.title = path:match("([^/]+)$") end
    return work
end
local function remember(path, entry)
    if entry.work then Fields.normalizeEpub(entry.work) end
    getCache()[path] = entry
    cache_dirty = true
    cache_revision = cache_revision + 1
    scheduleFlush()
end
-- Capture the fingerprint of the entry just read by a catalog worker.
-- Never stat again here: a replacement could arrive between the two reads.
function M.cachedFingerprint(path)
    local entry = cache and cache[path]
    if entry and entry.work then return entry.size, entry.mtime, entry.change end
end

-- A worker snapshot can be older than both the file and the parent cache.
function M.isCurrent(path, expected)
    local entry = getCache()[path]
    if
        expected
        and (
            not entry
            or not entry.work
            or entry.size ~= expected.size
            or entry.mtime ~= expected.mtime
            or entry.change ~= expected.change
        )
    then
        return false
    end
    return current(path, entry)
end

-- Warm cache only: library discovery never opens an uncached EPUB in the UI.
function M.cached(path, stat, borrow)
    local entry = getCache()[path]
    if current(path, entry, stat) then return result(path, entry, borrow), true end
    return nil, false
end
-- Worker-safe: no cache/history writes. Fingerprints travel with the result.
function M.inspect(path)
    local stat = lfs.attributes(path)
    if not stat or stat.mode ~= "file" then return end
    local work, ok = scan(path)
    if not ok then return end
    local entry = {
        path = path,
        size = stat.size,
        mtime = stat.modification,
        change = stat.change,
        metadata_version = METADATA_VERSION,
        work = work or false,
    }
    if current(path, entry) then return entry end
end
function M.accept(entry, borrow)
    if type(entry) ~= "table" or type(entry.path) ~= "string" or not current(entry.path, entry) then return end
    local path = entry.path
    entry.path = nil
    remember(path, entry)
    return result(path, entry, borrow)
end
function M.revision()
    return cache_revision
end
local hits, misses, failures = 0, 0, 0
function M.metrics()
    local works, other = 0, 0
    for __, entry in pairs(cache or {}) do
        if type(entry) == "table" and entry.work then
            works = works + 1
        else
            other = other + 1
        end
    end
    return {
        loaded = cache ~= nil,
        works = works,
        other = other,
        hits = hits,
        misses = misses,
        failures = failures,
        dirty = cache_dirty,
        saving = cache_worker,
    }
end

function M.read(path, stat, borrow)
    if type(path) ~= "string" or not path:lower():match("%.epub$") then return end
    local started = logger.isPerformance() and logger.nowMs()
    if started and not stat then stats = stats + 1 end
    stat = stat or lfs.attributes(path)
    if started then check_ms = check_ms + logger.nowMs() - started end
    if not stat or stat.mode ~= "file" then return end
    local entry = getCache()[path]
    if not current(path, entry, stat) then
        misses = misses + 1
        local work, ok = scan(path)
        if not ok then
            failures = failures + 1
            return
        end -- Retry transient archive failures.
        entry = {
            size = stat.size,
            mtime = stat.modification,
            change = stat.change,
            work = work or false,
            metadata_version = METADATA_VERSION,
        }
        remember(path, entry)
    else
        hits = hits + 1
    end
    return result(path, entry, borrow)
end

return M
