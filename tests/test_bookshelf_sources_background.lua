package.path = "./?.lua;" .. package.path
local H = dofile("tests/support/async.lua")
package.loaded.gettext = function(s)
    return s
end
local folder = "/books"
package.loaded["ao3lib.core.config"] = {
    readSetting = function()
        return folder
    end,
}
package.loaded["apps/filemanager/filemanagerutil"] = {
    getHomeFolder = function()
        return "/home"
    end,
}
local history_revision = 0
local native = {}
local reads, lookups = 0, 0
package.loaded["ao3lib.library.history"] = {
    revision = function()
        return history_revision
    end,
}
local works = {}
for i = 1, 200 do
    works["/books/" .. i .. ".epub"] =
        { id = i, title = "Book " .. i, authors = { "Author " .. i % 5 }, fandoms = i % 2 == 0 and { "Fandom" } or {} }
end
works["/books/1.epub"].summary = "Cached fallback"
works["/books/6.epub"].summary = "New summary"
works["/books/11.epub"].summary = "Worker only"
works["/books/16.epub"].summary = "Matching summary"
native["/books/1.epub"] = { description = "Native override" }
local stale
package.loaded["ao3lib.library.epub"] = {
    cachedFingerprint = function(path)
        assert(H.inChild() and works[path])
        return 100, 200, 300
    end,
    isCurrent = function(path, expected)
        assert(expected.size == 100 and expected.mtime == 200 and expected.change == 300)
        return path ~= stale
    end,
    cachedSummaries = function()
        assert(not H.inChild())
        return {
            ["/books/1.epub"] = "Cached fallback",
            ["/books/6.epub"] = "Old summary",
            ["/books/16.epub"] = "Matching summary",
        }
    end,
    read = function(path, _, borrow)
        assert(borrow, "Catalog workers should share EPUB metadata")
        if not H.inChild() and path == stale then return { id = 1, title = "Updated on disk" } end
        assert(H.inChild(), "EPUB metadata read on UI thread")
        reads = reads + 1
        return works[path]
    end,
}
local scans = 0
package.loaded["ao3lib.library.discovery"] = {
    scan = function(_, done, _, options)
        assert(options.read_only and options.borrow_metadata)
        scans = scans + 1
        local found = {}
        for path, work in pairs(works) do
            found[#found + 1] = { path = path }
        end
        done(found)
    end,
}
local notices, on_changed = 0, nil
local Sources = dofile("../bookshelf.koplugin/lib/bookshelf_sources.lua")
Sources.onChanged("test", function(id)
    notices = notices + 1
    if on_changed then on_changed(id) end
end)
package.loaded["lib/bookshelf_sources"] = Sources
local saved_source = { kind = "ao3_authors", id = "stored-shelf" }
local saved_sort = { { key = "series_name", reverse = true } }
local saved_filter = { author = "Author 1" }
-- Match the source/filter/sort values of the device's affected Genres shelf.
local fandom_source = { kind = "ao3_fandoms" }
local fandom_sort = { { key = "book_count", reverse = true } }
package.loaded["lib/bookshelf_settings_store"] = {
    read = function(key, default)
        if key == "tabs" then
            return {
                { source = saved_source, filter = {}, sort_priority = saved_sort },
                { source = { kind = "ao3_authors" }, filter = saved_filter, sort_priority = saved_sort },
                { id = "genres", source = fandom_source, filter = {}, sort_priority = fandom_sort },
            }
        end
        return default
    end,
}
package.loaded["lib/bookshelf_sort_engine"] = {
    chainedComparator = function(priority)
        assert(H.inChild(), "Sorting on UI thread")
        return function(a, b)
            if priority[1].key == "book_count" and a.book_count ~= b.book_count then
                if priority[1].reverse then return a.book_count > b.book_count end
                return a.book_count < b.book_count
            end
            if priority[1].reverse then return a.title > b.title end
            return a.title < b.title
        end
    end,
}
local generation, repo_epoch = 0, 0
local publication_invalidations = 0
local favorite = false
local generation_listener
local Repo = {
    dataGeneration = function()
        return generation
    end,
    onDataGeneration = function(owner, fn)
        generation_listener = function()
            fn(owner)
        end
    end,
    cacheEpoch = function()
        return repo_epoch
    end,
    invalidateBookCache = function(reason)
        assert(not H.inChild(), "Shelf publication must happen in the parent")
        assert(reason == "ao3-source")
        publication_invalidations = publication_invalidations + 1
        repo_epoch = repo_epoch + 1
    end,
    invalidateFavoritesCache = function()
        repo_epoch = repo_epoch + 1
    end,
    lightMetaFor = function(path)
        assert(H.inChild(), "Library metadata built on UI thread")
        lookups = lookups + 1
        if path == "/books/1.epub" then H.sleep(80) end
        return native[path] or {}
    end,
    getBySource = function(source, filter)
        assert(H.inChild(), "Whole-library filtering on UI thread")
        local all = Sources.list(source.kind)
        if not filter then return all end
        if filter.ao3_unread then return history_revision == 0 and all or {} end
        if filter.finished then
            local out = {}
            for _, book in ipairs(all) do
                if book._status == "complete" then out[#out + 1] = book end
            end
            return out
        end
        if filter.favorite then return favorite and all or {} end
        local out = {}
        for _, book in ipairs(all) do
            if book._ao3_fields.ao3_authors[1] == filter.author then out[#out + 1] = book end
        end
        return out
    end,
}
-- Inspect the actual decoded worker payload without retaining it in the test.
local background = require("ao3lib.ao3.background")
local run = background.run
local payloads = {}
background.run = function(task, done, opts)
    return run(task, function(result, err)
        if result then
            if result.catalog then
                for _, book in ipairs(result.catalog) do
                    local defaults = book._ao3_defaults
                    if book.filepath == "/books/16.epub" then
                        assert(defaults.cached_summary and not defaults.description and not book.description)
                    elseif book.filepath == "/books/6.epub" then
                        assert(defaults.description == "New summary" and not book.description)
                    end
                end
            end
            payloads[#payloads + 1] = {
                catalog = result.catalog and #result.catalog,
                members = result.members and type(result.members.ao3_fandoms.Fandom[1]),
                book = type(result.list[1].books[1]),
                paths = result.list[1].filepaths,
                defaults = result.defaults ~= nil,
            }
        end
        done(result, err)
    end, opts)
end
local clock, timing = 0
package.loaded["ui/time"] = {
    monotonic = function()
        clock = clock + 1000
        return clock
    end,
    to_us = function(t)
        return t
    end,
}
package.loaded.logger.dbg = function(line)
    if line:find("AO3 PERF shelf worker:", 1, true) then timing = line end
end
local log = require("ao3lib.core.logger")
log.setLevel("performance")
local Extension = require("ao3lib.bookshelf.sources")
assert(Extension.install(Repo))
assert(H.forks == 1, "AO3 grouped-shelf metadata should preload in a background worker at plugin startup")
local source = { kind = "ao3_authors" }
-- Use v6.5's actual subshelf memo and source-change handler: publishing a
-- worker result must evict the initially empty preview, not merely redraw it.
local file = assert(io.open("../bookshelf.koplugin/lib/bookshelf_widget.lua"))
local widget_source = file:read("*a")
file:close()
local memo_body = widget_source:match("\nfunction BookshelfWidget:_subShelfMemo%(slot, tab, compute%)\n(.-)\nend\n")
local preview
if memo_body then
    local env = setmetatable({
        Repo = Repo,
        require = function(name)
            if name == "lib/bookshelf_sources" then return Sources end
            assert(name == "lib/bookshelf_tab_model")
            return {
                generation = function()
                    return 1
                end,
                isShelves = function()
                    return false
                end,
            }
        end,
    }, { __index = _G })
    local load = assert(loadstring("return function(self,slot,tab,compute)\n" .. memo_body .. "\nend"))
    setfenv(load, env)
    preview = {
        _subShelfMemo = load(),
        _currentRegisteredSource = function()
            return { kind = "ao3_authors" }
        end,
        _shelvesHoldSource = function()
            return false
        end,
    }
    function preview:_rebuild()
        self.items = self:_subShelfMemo("members", { id = "authors", source = source }, function()
            return Repo.getBySource(source, nil, nil, 0, 10)
        end)
        self.covers = self:_subShelfMemo("covers4", { id = "authors", source = source }, function()
            return Repo.getBySource(source, nil, nil, 0, 4)
        end)
    end
    -- Bookshelf 6.8 delegates rebuilding and display refresh to this method.
    -- Model its rebuild here while leaving e-ink repaint decisions to Bookshelf.
    function preview:_redrawForSource()
        self:_rebuild()
    end
    local body = assert(
        widget_source:match(
            '    self%._on_source_changed = function%(id%)(.-)\n    end\n    require%("lib/bookshelf_sources"%)'
        )
    )
    assert(loadstring("return function(self,UIManager) self._on_source_changed=function(id)" .. body .. "\nend end"))()(
        preview,
        H.UI
    )
    on_changed = function(id)
        preview._on_source_changed(id)
    end
    preview:_rebuild()
    assert(#preview.items == 0 and #preview.covers == 0)
end
-- Simulate the reader leaving KOReader open through startup warmup before
-- visiting the grouped shelf for the first time.
H.drain()
assert(timing and timing:find("rebuild=true records=200 prepare_ms=%d+%.%d+ group_ms=1%.00"))
log.setLevel("info")
assert(
    payloads[1].catalog == 200
        and payloads[1].members == "number"
        and payloads[1].book == "number"
        and not payloads[1].paths
)
-- Native records reuse the published fields without another EPUB read or job.
local metadata = require("ao3lib.bookshelf.metadata")
local path = "/books/1.epub"
local hits, reads_before = metadata.lookupCounts()
local published = assert(Extension.catalogFields(path))
assert(metadata.get(path) == published and not Extension.catalogFields("/outside.epub"))
stale = path
assert(metadata.get(path).title == "Updated on disk", "Changed EPUB reused the old catalog")
stale = nil
local used, read_count = metadata.lookupCounts()
assert(used == hits + 1 and read_count == reads_before + 1 and H.forks == 1)
local fandoms, fandom_total = Repo.getBySource(fandom_source, {}, fandom_sort, 0, 10)
assert(
    fandom_total == 2 and #fandoms == 2 and fandoms[1].book_count == 100,
    "The device-style AO3 fandom shelf must be populated on its first fetch"
)
assert(H.forks == 1, "The device-style shelf must use the startup worker result")
local variant, variant_total = Repo.getBySource(saved_source, {}, saved_sort, 0, 2)
assert(
    variant_total == 5 and #variant == 2 and variant[1].title == "Author 4",
    "A saved shelf must be warmed with its actual sort and source"
)
local filtered, filtered_total = Repo.getBySource({ kind = "ao3_authors" }, saved_filter, saved_sort, 0, 2)
assert(
    filtered_total == 1 and filtered[1].title == "Author 1",
    "A saved filtered shelf must be warmed with its actual filter"
)
assert(H.forks == 1, "First visits to saved shelves should not start another worker")
-- An unchanged time-based rescan must not invalidate the warm results.
local real_time = os.time
os.time = function(...)
    return real_time(...) + 301
end
Repo.getBySource(saved_source, {}, saved_sort, 0, 2)
os.time = real_time
H.drain()
variant, variant_total = Repo.getBySource(saved_source, {}, saved_sort, 0, 2)
assert(
    variant_total == 5 and variant[1].title == "Author 4" and H.forks == 1,
    "An unchanged discovery scan must preserve warmed shelf results"
)
local page, total = Repo.getBySource(source, nil, nil, 0, 2)
assert(#page == 2 and total == 5, "The first shelf visit should use the completed startup warmup")
local forks = H.forks
assert(forks == 1, "Opening a warmed default shelf should not start another worker")
if preview then
    preview:_rebuild()
    assert(#preview.items == 5 and #preview.covers == 4)
end
-- Several shelves may request different predicates during the same redraw.
Repo.getBySource(source, { author = "Author 1" }, nil, 0, 2)
local responsive = false
H.UI:nextTick(function()
    responsive = true
end)
local queued = #H.jobs
for i = 1, queued do
    H.tick()
end
assert(responsive, "UI event was blocked behind the calculation")
H.drain()
page, total = Repo.getBySource(source, nil, nil, 0, 2)
assert(total == 5 and #page == 2 and page[1].book_count == 40)
assert(H.forks == 2, "Repeated queries should share a catalog and queue distinct filters")
background.run = run
assert(
    payloads[2].book == "number"
        and not payloads[2].catalog
        and not payloads[2].members
        and not payloads[2].defaults
        and not payloads[2].paths,
    "A filter should only send compact groups"
)
if Sources.revision then
    assert(publication_invalidations == 0 and repo_epoch == 0, "AO3 results must preserve native repository caches")
else
    assert(publication_invalidations >= 3, "Legacy Bookshelf previews require an epoch change")
end
if preview then
    assert(
        #preview.items == 5 and #preview.covers == 4,
        "The empty subshelf count/cover snapshots survived publication"
    )
end
page, total = Repo.getBySource(source, nil, nil, 2, 2)
assert(total == 5 and #page == 2 and H.forks == 2, "Paging recalculated the library")
page, total = Repo.getBySource(source, { author = "Author 1" }, nil, 0, 10)
assert(total == 1 and page[1].title == "Author 1" and page[1].book_count == 40)
for i, book in ipairs(page[1].books) do
    assert(book.filepath == page[1].filepaths[i] and works[book.filepath].authors[1] == "Author 1")
end
local members = Extension.members("ao3_authors", "Author 1")
assert(#members == 40)
for _, book in ipairs(members) do
    local expected = book.filepath == "/books/1.epub" and "Native override" or works[book.filepath].summary
    assert(book.description == expected and not book._ao3_defaults)
end
assert(#Extension.members("ao3_fandoms", "unused", true) == 100)
assert(H.forks == 2, "Opening a group recalculated all members")
-- Caller annotations on group rows must not pollute cached groups.
page[1].title = "mutated"
page[1].books[1].title = "mutated"
page[1].filepaths[1] = "mutated"
page = Repo.getBySource(source, { author = "Author 1" }, nil, 0, 10)
assert(page[1].title == "Author 1" and page[1].books[1].title ~= "mutated")
assert(page[1].filepaths[1] == page[1].books[1].filepath)
-- Count reads inside the fork, and inspect what was actually sent back.
local report
background.run = function(task, done, opts)
    return run(function()
        local result = task()
        result.reads, result.lookups = reads, lookups
        return result
    end, function(result, err)
        report = result
        done(result, err)
    end, opts)
end
local unread = { ao3_unread = { unread = true } }
Repo.getBySource(source, unread, nil, 0, 10)
H.drain()
assert(select(2, Repo.getBySource(source, unread, nil, 0, 10)) == 5)
local before_progress = H.forks
local fields = page[1].books[1]._ao3_fields
history_revision = history_revision + 1
page, total = Repo.getBySource(source, { author = "Author 1" }, nil, 0, 10)
assert(total == 1 and page[1].books[1]._ao3_fields == fields)
assert(#Extension.members("ao3_authors", "Author 1") == 40)
Repo.getBySource(fandom_source, {}, fandom_sort, 0, 10)
H.drain()
assert(H.forks == before_progress, "A chapter update must reuse metadata-only shelves")
Repo.getBySource(source, unread, nil, 0, 10)
H.drain()
assert(select(2, Repo.getBySource(source, unread, nil, 0, 10)) == 0)
assert(report.reads == 0 and report.lookups == 0 and not report.catalog and not report.members)

local changed_path = "/books/1.epub"
native[changed_path] = { _status = "complete", last_opened = 1234 }
generation = generation + 1
Sources.invalidate(changed_path)
Repo.getBySource(source, nil, nil, 0, 10)
H.drain()
assert(report.reads == 0 and report.lookups == 1 and not report.catalog and not report.members)
assert(report.list == true, "Default author groups should reuse their previous order")
local index, patch = next(report.changes)
assert(patch.description == "Cached fallback", "Native refresh lost the restored EPUB description")
assert(patch.filepath == changed_path and not next(report.changes, index) and not patch._ao3_fields)
page, total = Repo.getBySource(source, nil, nil, 0, 10)
assert(page[2].title == "Author 1" and page[2].latest == 1234)
assert(page[2].books[1]._status == "complete" and page[2].books[1]._ao3_fields == fields)
Repo.getBySource(source, { finished = true }, nil, 0, 10)
H.drain()
page, total = Repo.getBySource(source, { finished = true }, nil, 0, 10)
assert(total == 1 and page[1].book_count == 1 and page[1].filepaths[1] == changed_path)
native[changed_path] = {}
generation = generation + 1
Sources.invalidate(changed_path)
Repo.getBySource(source, { finished = true }, nil, 0, 10)
H.drain()
assert(select(2, Repo.getBySource(source, { finished = true }, nil, 0, 10)) == 0)
assert(report.lookups == 1 and report.reads == 0 and not report.members)
assert(Extension.members("ao3_authors", "Author 1")[1]._status == nil)
print("PASS: history-only filter refresh, single-record progress updates and stable membership")
-- A native invalidation with no data-generation change must refresh AO3
-- results too. Worker publications must not restart other queued queries.
Repo.getBySource(source, { favorite = true }, nil, 0, 10)
H.drain()
page, total = Repo.getBySource(source, { favorite = true }, nil, 0, 10)
assert(total == 0)
local unchanged_generation = generation
favorite = true
Repo.invalidateFavoritesCache()
Repo.getBySource(source, { favorite = true }, nil, 0, 10)
H.drain()
page, total = Repo.getBySource(source, { favorite = true }, nil, 0, 10)
assert(total == 5 and generation == unchanged_generation, "Native cache-only invalidation was ignored")
local warmed_forks = H.forks
Repo.getBySource(source, nil, nil, 0, 10)
Repo.getBySource(source, { favorite = true }, nil, 0, 10)
H.drain()
assert(H.forks == warmed_forks, "Publishing results started an invalidation loop")
-- An external invalidation during a worker run must reject its stale answer.
favorite = false
Repo.invalidateFavoritesCache()
Repo.getBySource(source, { favorite = true }, nil, 0, 10)
favorite = true
Repo.invalidateFavoritesCache()
Repo.getBySource(source, { favorite = true }, nil, 0, 10)
H.drain()
page, total = Repo.getBySource(source, { favorite = true }, nil, 0, 10)
assert(total == 5)
-- Metadata/progress changes reject in-flight results and rebuild on demand.
generation = generation + 1
page, total = Repo.getBySource(source, nil, nil, 0, 2)
assert(total == 5 and #page == 2, "Refresh should keep the previous snapshot visible")
generation = generation + 1
Repo.getBySource(source, nil, nil, 0, 2)
H.drain()
page, total = Repo.getBySource(source, nil, nil, 0, 10)
assert(total == 5)
-- A failed worker must not fall back to synchronous metadata reads or retry-loop.
generation = generation + 1
H.fail_fork = true
Repo.getBySource(source, nil, nil, 0, 2)
H.drain()
local failed_forks = H.forks
Repo.getBySource(source, nil, nil, 0, 2)
assert(H.forks == failed_forks and #H.stack == 1)
H.fail_fork = false
Sources.get("ao3_authors").refresh(nil, nil, function() end)
Repo.getBySource(source, nil, nil, 0, 2)
H.drain()
page, total = Repo.getBySource(source, nil, nil, 0, 10)
assert(total == 5 and notices > 0 and #H.warnings == 1)
-- Bookshelf can invalidate caches after AO3 startup warmup, without visiting
-- the AO3 shelf. Prepare its saved sort and filter again before the visit.
generation = generation + 1
repo_epoch = repo_epoch + 1
generation_listener()
H.drain()
local after_generation = H.forks
variant, variant_total = Repo.getBySource(saved_source, {}, saved_sort, 0, 2)
assert(
    variant_total == 5 and variant[1].title == "Author 4" and H.forks == after_generation,
    "A later metadata generation should rewarm saved shelves before they open"
)
Repo.invalidateFavoritesCache()
H.drain()
local after_epoch = H.forks
variant, variant_total = Repo.getBySource(saved_source, {}, saved_sort, 0, 2)
assert(
    variant_total == 5 and variant[1].title == "Author 4" and H.forks == after_epoch,
    "A cache-only invalidation should rewarm saved shelves before they open"
)
assert(scans == 2, "Only startup and manual refresh should walk directories")
assert(
    report.reads == 0 and not report.catalog and not report.members,
    "Native epoch changes must reuse EPUBs and memberships"
)
works[changed_path].authors = { "Changed author" }
Sources.get("ao3_downloaded").refresh(nil, nil, function() end)
H.drain()
assert(report.members.ao3_authors and not report.members.ao3_fandoms)
assert(#Extension.members("ao3_authors", "Changed author") == 1)
assert(metadata.get(changed_path).ao3_authors[1] == "Changed author")
assert(#Extension.members("ao3_authors", "Author 1") == 39)
assert(#Extension.members("ao3_fandoms", "unused", true) == 100)
background.run = run
-- Changing roots must clear the snapshot immediately, even with a worker pending.
generation = generation + 1
Repo.getBySource(source, nil, nil, 0, 2)
folder = "/different"
works = {}
page, total = Repo.getBySource(source, nil, nil, 0, 2)
assert(scans == 4)
assert(not Extension.catalogFields(changed_path), "Old-root metadata survived the catalog reset")
assert(total == 0 and #page == 0, "Old-root books leaked into a new source")
H.drain()
page, total = Repo.getBySource(source, nil, nil, 0, 10)
assert(total == 0)
print(
    "PASS: real-process AO3 shelf metadata/filter/group/sort; responsive UI; cached paging/member drilldown; queued filters; stale results; worker failure and refresh"
)
