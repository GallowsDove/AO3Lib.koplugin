-- Keep whole-library metadata, filtering and grouping off the UI thread.
local Background = require('ao3lib.ao3.background')
local _ = require('gettext')
local M = {}
local copy = require("ao3lib.core.table").shallowCopy
local function clones(list)
    local out={};for i,v in ipairs(list or {}) do out[i]=copy(v) end;return out
end
-- Bookshelf filters shallow copies of the records. Match by path, not table
-- identity, and send only positions within this generation's catalog.
local function compact(groups,positions)
    for _,group in ipairs(groups) do
        for i,book in ipairs(group.books) do
            group.books[i]=assert(positions[book.filepath],"AO3 shelf record missing from catalog")
        end
        group.filepaths=nil
    end
    return groups
end
local function expand(catalog,indices,paths)
    local books={}
    for i,index in ipairs(indices or {}) do
        local book=catalog[index]
        books[i]=copy(book)
        if paths then paths[i]=book.filepath end
    end
    return books
end
-- Filters are maps; their insertion order must not create distinct cache entries.
local function key(value)
    if type(value)~='table' then
        local text=type(value)..':'..tostring(value)
        return #text..':'..text
    end
    local parts={}
    for k,v in pairs(value) do
        local part=key(k)..'='..key(v);parts[#parts+1]=#part..':'..part
    end
    table.sort(parts)
    return '{'..table.concat(parts,';')..'}'
end
local function trace(...)
    local logger=require('ao3lib.core.logger')
    if logger.info then logger.info('AO3 shelf cache:',...) end
end
local function queryId(id)
    local hash=0
    for i=1,#id do hash=(hash*33+id:byte(i))%2147483647 end
    return tostring(hash)
end
function M.new(options)
    local self={catalog={},queries={},previous={},queue={},epoch=0,trace_misses={}}
    local pump
    local function synchronize()
        local stamp=options.stamp()
        if stamp~=self.stamp then
            trace('generation changed',tostring(self.stamp),'->',stamp)
            self.stamp=stamp;self.epoch=self.epoch+1
            -- Retain at most one old generation, even across repeated invalidations.
            if self.catalog_stamp then
                self.previous={}
                for id,entry in pairs(self.queries) do
                    if entry.list then self.previous[id]=entry end
                end
            end
            self.queries={};self.queue={};self.catalog_stamp=nil
            local job=self.job;self.job=nil
            if job then job:cancel() end
        end
    end
    function self:clear()
        self.stamp=nil;self.catalog={};self.members_index=nil
        self.queries={};self.previous={};synchronize()
    end
    local function request(query,bootstrap)
        synchronize()
        local id=key(query)
        if query.kind and not (self.queries[id] and self.queries[id].list)
                and not self.trace_misses[id] then
            self.trace_misses[id]=true
            trace('miss',query.kind,'query',queryId(id),'scan busy',tostring(options.busy()))
        end
        if options.busy() and not bootstrap then return self.queries[id] end
        if not self.queries[id] then
            self.queries[id]={pending=true}
            -- Shelf editors can mutate filters while another query is queued.
            local buffer=require('string.buffer')
            self.queue[#self.queue+1]={id=id,query=buffer.decode(buffer.encode(query)),bootstrap=bootstrap}
            pump()
        end
        return self.queries[id]
    end
    pump=function()
        if self.job then return end
        -- Startup may already have answered other queued saved shelves.
        local item
        repeat
            item=table.remove(self.queue,1)
            if not item then return end
        until self.queries[item.id] and self.queries[item.id].pending
        local epoch,stamp=self.epoch,self.stamp
        trace('worker started',item.query.kind or 'catalog','query',queryId(item.id))
        self.job=Background.run(function()
            self.worker=true
            local needs_warm=self.catalog_stamp~=stamp
            local paths=needs_warm and item.bootstrap and options.bootstrap and options.bootstrap() or nil
            local catalog=not needs_warm and self.catalog or options.build(paths)
            self.worker_catalog=catalog
            local positions={}
            for i,book in ipairs(catalog) do positions[book.filepath]=i end
            local list=item.query.kind and compact(options.group(item.query),positions) or nil
            if not needs_warm then return {list=list} end
            local members={}
            for _,spec in ipairs(options.specs) do
                local index={};members[spec.key]=index
                for _,group in ipairs(compact(options.groupAll(catalog,spec),positions)) do
                    local name=group.title
                    if group._fanfic_ao3.unknown then name=false end
                    index[name]=group.books
                end
            end
            local defaults={}
            local queries=type(options.default_queries)=='function' and options.default_queries()
                or options.default_queries or {}
            for _,query in ipairs(queries) do
                local query_id=key(query)
                if query_id~=item.id and not defaults[query_id] then
                    defaults[query_id]=compact(options.group(query),positions)
                end
            end
            return {catalog=catalog,members=members,list=list,defaults=defaults}
        end,function(result,err)
            if epoch~=self.epoch then return end
            self.job=nil
            if options.stamp()~=stamp then synchronize();options.changed();return end
            local entry=self.queries[item.id]
            if result then
                local warmed=0
                for _ in pairs(result.defaults or {}) do warmed=warmed+1 end
                if result.catalog then
                    self.catalog,self.members_index=result.catalog,result.members
                    self.catalog_stamp=stamp
                end
                trace('worker ready',item.query.kind or 'catalog','records',#self.catalog,
                    'saved queries',warmed,'query',queryId(item.id))
                for id in pairs(result.defaults or {}) do
                    trace('warmed query',queryId(id))
                    self.trace_misses[id]=nil
                end
                entry.catalog=self.catalog
                entry.list=result.list;entry.pending=nil
                self.previous[item.id]=nil
                for id,default_list in pairs(result.defaults or {}) do
                    local default_entry=self.queries[id] or {}
                    default_entry.catalog=self.catalog
                    default_entry.list=default_list;default_entry.pending=nil;default_entry.failed=nil
                    self.queries[id]=default_entry;self.previous[id]=nil
                end
                -- Bound retained filter/sort variants. Pending requests must survive.
                local count=0
                for id,cached in pairs(self.queries) do
                    if not cached.pending then
                        count=count+1
                        if count>64 and id~=item.id then self.queries[id]=nil end
                    end
                end
                options.changed()
                -- Once the visible shelves have requested their replacements,
                -- don't let unused filter variants pin the entire old catalog.
                if result.catalog then
                    for id in pairs(self.previous) do
                        if not self.queries[id] then self.previous[id]=nil end
                    end
                end
            else
                entry.pending=nil;entry.failed=true
                if not Background.isCancelled(err) then
                    require('ao3lib.core.logger').warn('AO3 shelf calculation failed:',err)
                    require('ui/uimanager'):show(require('ui/widget/infomessage'):new{
                        text=_('Could not prepare the AO3 shelf. Refresh the shelf to try again.')})
                end
            end
            pump()
        end,{valid=function() return epoch==self.epoch and options.stamp()==stamp end})
    end
    function self:records()
        if self.worker then return clones(self.worker_catalog) end
        synchronize()
        if self.catalog_stamp~=self.stamp then request({}) end
        return clones(self.catalog)
    end
    -- Discovery and the startup worker enumerate paths in different orders.
    -- Only a published catalog from the current generation can be reused.
    function self:matchesPaths(paths)
        if self.catalog_stamp~=options.stamp() or #self.catalog~=#paths then return false end
        local remaining={}
        for _,book in ipairs(self.catalog) do remaining[book.filepath]=true end
        for _,path in ipairs(paths) do
            if not remaining[path] then return false end
            remaining[path]=nil
        end
        return true
    end
    function self:bootstrap(source,priority)
        return request({kind=source.kind,source=source,priority=priority},true)
    end
    function self:groups(source,filter,priority,offset,limit)
        local query={kind=source.kind,source=source,filter=filter,priority=priority}
        local entry=request(query)
        if not (entry and entry.list) then entry=self.previous[key(query)] end
        local list=entry and entry.list or {}
        local page,total={},#list
        for i=(offset or 0)+1,math.min((offset or 0)+(limit or total),total) do
            local group=copy(list[i])
            group.filepaths={}
            group.books=expand(entry.catalog,group.books,group.filepaths)
            page[#page+1]=group
        end
        return page,total
    end
    function self:members(field,value,unknown)
        synchronize()
        if self.catalog_stamp~=self.stamp then request({}) end
        local index=self.members_index and self.members_index[field]
        if unknown then value=false end
        return expand(self.catalog,index and index[value])
    end
    return self
end
return M
