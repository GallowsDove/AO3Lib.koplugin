-- Keep whole-library metadata, filtering and grouping off the UI thread.
local Background = require("ao3lib.ao3.background")
local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local M = {}
local copy = require("ao3lib.core.table").shallowCopy
-- LuaJIT encodes recurring table keys as dictionary indexes. The worker and
-- parent share this order through fork; no dictionary is sent over the wire.
local result_dict = {
    "filepath",
    "filename",
    "format",
    "title",
    "author",
    "authors",
    "description",
    "lang",
    "series_name",
    "series_num",
    "extra_series",
    "author_sort",
    "title_sort",
    "calibre",
    "genres",
    "genre_sources",
    "_ao3_fields",
    "_ao3_defaults",
    "cached_summary",
    "size",
    "mtime",
    "change",
    "id",
    "series_ids",
    "wordcount",
    "chapters",
    "ao3_authors",
    "ao3_categories",
    "ao3_ratings",
    "ao3_warnings",
    "ao3_fandoms",
    "ao3_relationships",
    "ao3_characters",
    "ao3_tags",
    "ao3_completion",
    "books",
    "book_count",
    "latest",
}

-- Compact only after the worker finishes filtering and sorting. A changed
-- EPUB or cold parent cache still sends its full fallback description once.
local function compact(catalog, summaries)
    local reused = 0
    for _, book in ipairs(catalog) do
        local defaults = book._ao3_defaults
        if defaults.description then
            if book.description == defaults.description then book.description = nil end
            if summaries and summaries[book.filepath] == defaults.description then
                defaults.description, defaults.cached_summary = nil, true
                reused = reused + 1
            end
        end
    end
    return reused
end

local function restore(catalog, summaries)
    for _, book in ipairs(catalog) do
        local defaults = book._ao3_defaults
        if defaults.cached_summary then
            defaults.description, defaults.cached_summary = summaries[book.filepath], nil
        end
        if book.description == nil then book.description = defaults.description end
    end
end

local function clone(book)
    local record = copy(book)
    record._ao3_defaults = nil
    return record
end
local function clones(list)
    local out = {}
    for i, v in ipairs(list or {}) do
        out[i] = clone(v)
    end
    return out
end
-- Membership is expressed as catalog positions. Progress and native filters
-- change which positions are visible, never which authors or fandoms own them.
local function membership(catalog, field)
    local index = {}
    local function add(name, i)
        local members = index[name]
        if not members then
            members = {}
            index[name] = members
        end
        members[#members + 1] = i
    end
    for i, book in ipairs(catalog) do
        local values = book._ao3_fields[field]
        if #values == 0 and field == "ao3_fandoms" then add(false, i) end
        for _, name in ipairs(values) do
            add(name, i)
        end
    end
    return index
end

local function sameMembership(before, after, field)
    if #before ~= #after then return false end
    for i, book in ipairs(after) do
        if before[i].filepath ~= book.filepath then return false end
        local a, b = before[i]._ao3_fields[field], book._ao3_fields[field]
        if #a ~= #b then return false end
        for j, name in ipairs(a) do
            if b[j] ~= name then return false end
        end
    end
    return true
end

local function applyChanges(catalog, changes)
    local resort = false
    for i, fields in pairs(changes) do
        local old, record = catalog[i], copy(fields)
        if old.title ~= record.title then resort = true end
        record._ao3_defaults, record._ao3_fields = old._ao3_defaults, old._ao3_fields
        catalog[i] = record
    end
    return resort
end

-- The member positions and order of these groups do not depend on progress.
-- Their latest-opened timestamps are read from the visible page's records.
local function stableOrder(query)
    if query.filter then return false end
    for _, level in ipairs(query.priority or {}) do
        if level.key ~= "series_name" and level.key ~= "book_count" then return false end
    end
    return true
end

local function expand(catalog, indices, paths)
    local books = {}
    for i, index in ipairs(indices or {}) do
        local book = catalog[index]
        books[i] = clone(book)
        if paths then paths[i] = book.filepath end
    end
    return books
end
-- Filters are maps; their insertion order must not create distinct cache entries.
local function key(value)
    if type(value) ~= "table" then
        local text = type(value) .. ":" .. tostring(value)
        return #text .. ":" .. text
    end
    local parts = {}
    for k, v in pairs(value) do
        local part = key(k) .. "=" .. key(v)
        parts[#parts + 1] = #part .. ":" .. part
    end
    table.sort(parts)
    return "{" .. table.concat(parts, ";") .. "}"
end
local function historyRevision()
    local history = require("ao3lib.library.history")
    return history.revision and history.revision() or 0
end

-- Chapter history is read only by the unread predicate. A worker that
-- started before a chapter change can only populate the old query key.
local function queryKey(query, revision)
    local unread = query.filter and query.filter.ao3_unread
    if type(unread) == "table" and next(unread) then
        return key(query) .. ":" .. tostring(revision or historyRevision())
    end
    return key(query)
end

local function groups(options, query, catalog, members, sort)
    if not query.kind then return end
    local spec = options.specs[query.kind]
    local selected
    if query.filter then
        selected = {}
        for _, book in ipairs(options.filtered(query)) do
            selected[book.filepath] = true
        end
    end
    local list = {}
    for name, indices in pairs(members[spec.key]) do
        local books, latest = selected and {} or indices, 0
        for _, i in ipairs(indices) do
            local book = catalog[i]
            if not selected or selected[book.filepath] then
                if selected then books[#books + 1] = i end
                latest = math.max(latest, tonumber(book.last_opened) or 0)
            end
        end
        if #books > 0 then
            local title = name or _("Unknown fandom")
            list[#list + 1] = {
                kind = spec.kind,
                title = title,
                series_name = title,
                books = books,
                book_count = #books,
                latest = latest,
                _fanfic_ao3 = { key = spec.key, value = title, source = "ao3_downloaded", unknown = not name or nil },
            }
        end
    end
    table.sort(list, sort.chainedComparator(query.priority))
    return list
end

local function trace(...)
    if logger.info then logger.info("AO3 shelf cache:", ...) end
end
local function queryId(id)
    local hash = 0
    for i = 1, #id do
        hash = (hash * 33 + id:byte(i)) % 2147483647
    end
    return tostring(hash)
end
function M.new(options)
    local self = { catalog = {}, queries = {}, previous = {}, queue = {}, epoch = 0, trace_misses = {} }
    local pump
    local function synchronize()
        local stamp = options.stamp()
        if stamp ~= self.stamp then
            trace("generation changed", tostring(self.stamp), "->", stamp)
            self.stamp = stamp
            self.epoch = self.epoch + 1
            -- Retain at most one old generation, even across repeated invalidations.
            if self.view_stamp then
                self.previous = {}
                for id, entry in pairs(self.queries) do
                    if entry.list then self.previous[id] = entry end
                end
            end
            self.queries = {}
            self.queue = {}
            self.view_stamp = nil
            local job = self.job
            self.job = nil
            if job then job:cancel() end
        end
    end
    function self:progressChanged(path)
        if not path then
            self.all_progress = true
            return
        end
        local generation = options.dataGeneration()
        local last = self.progress_generation or self.data_generation
        if last and generation ~= last and (type(last) ~= "number" or generation ~= last + 1) then
            self.all_progress = true
        end
        self.progress_generation = generation
        self.progress_paths = self.progress_paths or {}
        self.progress_paths[path] = true
    end
    function self:clear()
        self.stamp = nil
        self.view_stamp = nil
        self.catalog_stamp = nil
        self.catalog = {}
        self.members_index = nil
        self.positions = nil
        self.progress_paths, self.progress_generation, self.all_progress = nil, nil, nil
        self.queries = {}
        self.previous = {}
        synchronize()
    end
    local function request(query, bootstrap)
        synchronize()
        local id = queryKey(query)
        if query.kind and not (self.queries[id] and self.queries[id].list) and not self.trace_misses[id] then
            self.trace_misses[id] = true
            trace("miss", query.kind, "query", queryId(id), "scan busy", tostring(options.busy()))
        end
        if options.busy() and not bootstrap then return self.queries[id] end
        if not self.queries[id] then
            self.queries[id] = { pending = true }
            -- Shelf editors can mutate filters while another query is queued.
            local buffer = require("string.buffer")
            self.queue[#self.queue + 1] =
                { id = id, query = buffer.decode(buffer.encode(query)), bootstrap = bootstrap }
            pump()
        end
        return self.queries[id]
    end
    pump = function()
        if self.job then return end
        -- Startup may already have answered other queued saved shelves.
        local item
        repeat
            item = table.remove(self.queue, 1)
            if not item then return end
        until self.queries[item.id] and self.queries[item.id].pending
        local epoch, stamp = self.epoch, self.stamp
        local structure = options.catalogStamp()
        local generation = options.dataGeneration()
        local history = historyRevision()
        local rebuild = self.catalog_stamp ~= structure
        local warm = self.view_stamp ~= stamp
        trace("worker started", item.query.kind or "catalog", "query", queryId(item.id), "rebuild", tostring(rebuild))
        local submitted = logger.isPerformance() and logger.nowMs()
        local summaries = rebuild and options.summaries and options.summaries()
        local ready = submitted and logger.nowMs()
        self.job = Background.run(function()
            local started = submitted and logger.nowMs()
            self.worker = true
            local catalog, members = self.catalog, self.members_index
            local changes, targeted, new_members
            local replace = rebuild
            if rebuild then
                local paths = item.bootstrap and options.bootstrap and options.bootstrap() or nil
                catalog = options.build(paths)
            elseif warm then
                -- A path-specific progress event only needs that native record.
                -- A broader generation change may replace any light metadata.
                if not self.all_progress and self.progress_generation == generation then
                    targeted = self.progress_paths
                end
                changes = options.refresh(catalog, targeted)
                catalog = copy(catalog)
                if applyChanges(catalog, changes) then
                    table.sort(catalog, options.byTitle)
                    replace, changes, targeted = true, nil, nil
                end
            end
            if replace then
                members = copy(members)
                new_members = {}
                for _, spec in pairs(options.specs) do
                    local field = spec.key
                    if not members[field] or not sameMembership(self.catalog, catalog, field) then
                        members[field] = membership(catalog, field)
                        new_members[field] = members[field]
                    end
                end
            end
            local prepared = started and logger.nowMs()
            self.worker_catalog = catalog
            local sort = require("lib/bookshelf_sort_engine")
            local sort_key = sort.keySignature and sort.keySignature() or ""
            local function calculate(query, id)
                -- true tells the parent to keep its list, avoiding a round trip
                -- for thousands of unchanged member positions.
                if not replace and self.sort_key == sort_key and self.previous[id] and stableOrder(query) then
                    return true
                end
                return groups(options, query, catalog, members, sort)
            end
            local list = calculate(item.query, item.id)
            local defaults = warm and {} or nil
            for _, query in ipairs(warm and options.default_queries() or {}) do
                local query_id = queryKey(query, history)
                if query_id ~= item.id and not defaults[query_id] then
                    defaults[query_id] = calculate(query, query_id)
                end
            end
            local result = { list = list }
            if warm then
                result.catalog, result.members = replace and catalog or nil, new_members
                result.changes, result.defaults, result.sort_key = changes, defaults, sort_key
            end
            if started then
                result.prepare_ms = prepared - started
                result.group_ms = logger.nowMs() - prepared
            end
            if result.catalog then
                local packing = started and logger.nowMs()
                local reused = compact(result.catalog, summaries)
                if started then
                    result.pack_ms = logger.nowMs() - packing
                    result.reused = reused
                end
            end
            return result
        end, function(result, err)
            if epoch ~= self.epoch then return end
            self.job = nil
            if options.stamp() ~= stamp then
                synchronize()
                options.changed()
                return
            end
            local entry = self.queries[item.id]
            if result then
                local warmed = 0
                for _ in pairs(result.defaults or {}) do
                    warmed = warmed + 1
                end
                if result.catalog then
                    local restoring = submitted and logger.nowMs()
                    restore(result.catalog, summaries)
                    if submitted then
                        logger.perf(
                            "catalog transfer: summaries=%d snapshot_ms=%.2f pack_ms=%.2f restore_ms=%.2f",
                            result.reused,
                            ready - submitted,
                            result.pack_ms,
                            logger.nowMs() - restoring
                        )
                    end
                    self.catalog = result.catalog
                    self.positions = nil
                    self.members_index = self.members_index or {}
                    for field, index in pairs(result.members) do
                        self.members_index[field] = index
                    end
                    self.catalog_stamp = structure
                elseif result.changes then
                    applyChanges(self.catalog, result.changes)
                end
                if warm then
                    self.view_stamp = stamp
                    self.sort_key = result.sort_key
                    self.data_generation = generation
                    self.progress_paths, self.progress_generation, self.all_progress = nil, nil, nil
                end
                if submitted then
                    logger.perf(
                        "shelf worker: rebuild=%s records=%d prepare_ms=%.2f group_ms=%.2f elapsed_ms=%.2f",
                        tostring(rebuild),
                        #self.catalog,
                        result.prepare_ms,
                        result.group_ms,
                        logger.nowMs() - submitted
                    )
                end
                trace(
                    "worker ready",
                    item.query.kind or "catalog",
                    "records",
                    #self.catalog,
                    "saved queries",
                    warmed,
                    "query",
                    queryId(item.id)
                )
                for id in pairs(result.defaults or {}) do
                    trace("warmed query", queryId(id))
                    self.trace_misses[id] = nil
                end
                entry.catalog = self.catalog
                entry.list = result.list == true and self.previous[item.id].list or result.list
                entry.pending = nil
                self.previous[item.id] = nil
                for id, default_list in pairs(result.defaults or {}) do
                    local default_entry = self.queries[id] or {}
                    default_entry.catalog = self.catalog
                    default_entry.list = default_list == true and self.previous[id].list or default_list
                    default_entry.pending = nil
                    default_entry.failed = nil
                    self.queries[id] = default_entry
                    self.previous[id] = nil
                end
                -- Bound retained filter/sort variants. Pending requests must survive.
                local count = 0
                for id, cached in pairs(self.queries) do
                    if not cached.pending then
                        count = count + 1
                        if count > 64 and id ~= item.id then self.queries[id] = nil end
                    end
                end
                self.trace_misses[item.id] = nil
                options.changed()
                -- Once the visible shelves have requested their replacements,
                -- don't let unused filter variants pin the entire old catalog.
                if warm then
                    for id in pairs(self.previous) do
                        if not self.queries[id] then self.previous[id] = nil end
                    end
                end
            else
                entry.pending = nil
                entry.failed = true
                if not Background.isCancelled(err) then
                    require("ao3lib.core.logger").warn("AO3 shelf calculation failed:", err)
                    require("ui/uimanager"):show(require("ui/widget/infomessage"):new({
                        text = _("Could not prepare the AO3 shelf. Refresh the shelf to try again."),
                    }))
                end
            end
            pump()
        end, {
            result_dict = result_dict,
            valid = function()
                return epoch == self.epoch and options.stamp() == stamp
            end,
        })
    end
    -- Position indexes survive in-place native metadata refreshes. A
    -- replacement catalog (including a re-sort) drops the index above.
    function self:recordForPath(path)
        if self.catalog_stamp ~= options.catalogStamp() then return end
        if not self.positions then
            self.positions = {}
            for i, book in ipairs(self.catalog) do
                self.positions[book.filepath] = i
            end
        end
        return self.catalog[self.positions[path]]
    end
    function self:records()
        if self.worker then return clones(self.worker_catalog) end
        synchronize()
        if self.view_stamp ~= self.stamp then request({}) end
        return clones(self.catalog)
    end
    -- Discovery and the startup worker enumerate paths in different orders.
    -- Only a published catalog from the current generation can be reused.
    function self:matchesPaths(paths)
        if self.catalog_stamp ~= options.catalogStamp() or #self.catalog ~= #paths then return false end
        local remaining = {}
        for _, book in ipairs(self.catalog) do
            remaining[book.filepath] = true
        end
        for _, path in ipairs(paths) do
            if not remaining[path] then return false end
            remaining[path] = nil
        end
        return true
    end
    function self:bootstrap(source, priority)
        return request({ kind = source.kind, source = source, priority = priority }, true)
    end
    function self:groups(source, filter, priority, offset, limit)
        local query = { kind = source.kind, source = source, filter = filter, priority = priority }
        local entry = request(query)
        if not (entry and entry.list) then entry = self.previous[queryKey(query)] end
        local list = entry and entry.list or {}
        local page, total = {}, #list
        for i = (offset or 0) + 1, math.min((offset or 0) + (limit or total), total) do
            local group = copy(list[i])
            group.filepaths = {}
            group.books = expand(entry.catalog, group.books, group.filepaths)
            group.latest = 0
            for _, book in ipairs(group.books) do
                group.latest = math.max(group.latest, tonumber(book.last_opened) or 0)
            end
            page[#page + 1] = group
        end
        return page, total
    end
    function self:members(field, value, unknown)
        synchronize()
        if self.view_stamp ~= self.stamp then request({}) end
        local index = self.members_index and self.members_index[field]
        if unknown then value = false end
        return expand(self.catalog, index and index[value])
    end
    return self
end
return M
