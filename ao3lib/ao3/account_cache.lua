-- Account highlights live only in this KOReader session. Each list owns its
-- refresh ticket and listeners even when both share one homepage request.
local M = { ttl = 300 }
local function normalize(name)
    return tostring(name or ""):gsub("%s+", " "):match("^%s*(.-)%s*$"):lower()
end
local function currentDomain()
    return require("ao3lib.core.config"):readSetting("AO3_domain")
end

function M.new(options)
    local cache = {}
    local values, username, domain, loaded_at, last_attempt
    local snapshot
    local loading, generation = false, 0
    local listeners = setmetatable({}, { __mode = "k" })
    local function notify()
        for owner, callback in pairs(listeners) do
            local ok, err = pcall(callback, owner)
            if not ok then require("ao3lib.core.logger").warn(options.warning, err) end
        end
    end
    function cache.watch(owner, callback)
        listeners[owner] = callback
    end
    function cache.unwatch(owner)
        listeners[owner] = nil
    end
    function cache.pending()
        return loading and not values
    end
    function cache.invalidate()
        generation = generation + 1
        snapshot = nil
        values, username, domain, loaded_at, last_attempt = nil, nil, nil, nil, nil
        loading = false
        notify()
    end
    function cache.remember(result)
        if not result or not result.success or not result.username or type(result[options.field]) ~= "table" then
            return
        end
        local names = {}
        for _, item in ipairs(result[options.field]) do
            if item.name then names[normalize(item.name)] = item.name end
        end
        generation = generation + 1
        snapshot = options.keep_list and result or nil
        values, username, domain = names, result.username, currentDomain()
        loaded_at, loading = os.time(), false
        notify()
    end
    -- Borrow the original ordered list, including IDs. Reads never refresh its age.
    function cache.snapshot()
        if not snapshot or snapshot.domain ~= currentDomain() or not snapshot.fetched_at then return end
        local age = os.time() - snapshot.fetched_at
        if age >= 0 and age < M.ttl then return snapshot end
    end
    -- A cancelled write can still reach AO3. Retain the highlight names
    -- but do not use the old list to prepare another write.
    function cache.discardSnapshot()
        snapshot = nil
    end
    function cache.lookup(name)
        if values and domain == currentDomain() then return values[normalize(name)] end
    end
    function cache.contains(name)
        return cache.lookup(name) ~= nil
    end
    function cache.observeSession(status)
        if values and status and status.success and (not status.logged_in or status.username ~= username) then
            cache.invalidate()
        end
    end
    function cache.set(name, present)
        snapshot = nil
        generation = generation + 1
        loading = false
        last_attempt = nil
        if values and domain == currentDomain() then
            values[normalize(name)] = present and name or nil
            loaded_at = os.time()
            notify()
        else
            cache.ensure()
        end
    end
    function cache.ensure()
        local active_domain = currentDomain()
        if domain and domain ~= active_domain then cache.invalidate() end
        local now = os.time()
        if
            loading
            or (values and now - loaded_at < M.ttl)
            or (not values and last_attempt and now - last_attempt < 60)
        then
            return
        end
        local ok, network = pcall(require, "ui/network/manager")
        if not ok or not network.isConnected or not network:isConnected() then return end
        if not require("ao3lib.ao3.background").available() then return end
        loading = true
        last_attempt = now
        local ticket = generation
        require("ao3lib.ao3.highlight_refresh").queue(options.key, function()
            return ticket == generation
        end, function(result)
            if ticket ~= generation then return end
            loading = false
            if currentDomain() ~= active_domain then
                cache.invalidate()
                return
            end
            if result and result.success then
                cache.remember(result)
            elseif options.notify_failure then
                notify()
            end
        end)
    end
    return cache
end
return M
