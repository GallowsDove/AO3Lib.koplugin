local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local Config = require("ao3lib.core.config")
local Session = require("ao3lib.ao3.session")

local M = {}

local function getAO3URL()
    return Config:readSetting("AO3_domain")
end

-- Account actions must not load caches that the UI has not used yet.
local accountCaches = { "ao3lib.ao3.favorite_cache", "ao3lib.ao3.mute_cache" }
local function notifyAccountCaches(method, ...)
    for _, module in ipairs(accountCaches) do
        local cache = package.loaded[module]
        if cache then cache[method](...) end
    end
end

local function observeSessionResult(name, result)
    if not result.success and not Session.inWorker() and require("ao3lib.ao3.rate_limit").active() then
        local menu = package.loaded["ao3lib.ui.menu"]
        local window = menu and menu.menuWidget
        if window and window.refreshLimit then window:refreshLimit() end
    end
    if result.success and (name == "startLoggedInSession" or name == "endLoggedInSession") then
        local subscriptions = package.loaded["ao3lib.ui.subscriptions"]
        if subscriptions then subscriptions.changed() end
    end
    if name == "getSessionStatus" then
        notifyAccountCaches("observeSession", result)
    elseif name == "startLoggedInSession" and result.success then
        local favorites = package.loaded["ao3lib.ao3.favorite_cache"]
        if favorites then favorites.ensure() end
    end
    return result
end

local function incomplete(result, payload)
    return result.success and payload and type(result[payload]) ~= "table"
end

local function runWorker(client, Background, operation, name, payload, ...)
    assert(coroutine.running(), "AO3 request requires a network continuation")
    local args = { n = select("#", ...), ... }
    local download
    if name == "downloadEpub" then
        local failure
        download, failure = require("ao3lib.library.download_file").reserveWorker(args[3], args[4], args[5])
        if not download then return failure end
    end
    local cookies = Session.loadCookies()
    local revision, domain = Session.statusRevision(), getAO3URL()
    local packet, err = Background.await(function(progress)
        Session.beginWorker(cookies)
        local result
        if download then
            result = require("ao3lib.ao3.download").epub(args[2], args[3], args[4], nil, download.path, progress)
        else
            result = operation(unpack(args, 1, args.n))
        end
        return { result = result, cookies = Session.changedCookies(), status_change = Session.changedStatus() }
    end, {
        progress = download ~= nil,
        text = (name:match("^get") or name:match("^search") or download)
                and _("Loading from AO3…\n\nTap or press Back to cancel.")
            or _(
                "Contacting AO3…\n\nTap or press Back to stop waiting. An account action may already have completed; check before trying again."
            ),
        cleanup = download and download.cleanup,
    })
    if not packet then
        return { success = false, unexpected_response = true, error = err or _("AO3 request failed.") }
    end
    -- A worker may have observed several cookie rotations. Its local
    -- revision only becomes valid once the parent publishes that identity.
    local form = type(packet.result) == "table" and packet.result.form_state
    if form then form.revision = nil end
    if domain == getAO3URL() and revision == Session.statusRevision() then
        local discard_cookies = packet.cookies and Background.isDetached()
        if packet.cookies and not discard_cookies then Session.saveCookies(packet.cookies) end
        if not discard_cookies or packet.status_change == false then
            Session.applyStatus(packet.status_change, revision)
            if form and packet.status_change and packet.status_change.username == form.username then
                form.revision = Session.statusRevision()
            end
        end
    end
    local result = packet.result
    if type(result) ~= "table" then return { success = false, error = _("AO3 returned an unexpected response.") } end
    if download and result.success then result = download.commit(result) end

    if incomplete(result, payload) then
        return { success = false, unexpected_response = true, error = _("AO3 returned incomplete data.") }
    end
    if result.auth_required then Session.invalidateStatus() end
    if result.auth_required and not Background.isDetached() and not client.recovering_auth then
        client.recovering_auth = true
        local ok, authenticated = pcall(require("ao3lib.ui.auth").recover, client)
        if ok and authenticated then
            local retried, value = pcall(client[name], unpack(args, 1, args.n))
            client.recovering_auth = nil
            if not retried then error(value, 0) end
            return value
        end
        client.recovering_auth = nil
        if not ok then error(authenticated, 0) end
    end
    return observeSessionResult(name, result)
end

local function invalidResult(name, reason)
    logger.warn("AO3Lib: operation failed", name, reason)
    return {
        success = false,
        unexpected_response = true,
        error = _(
            "AO3 returned an unexpected response. The site may be unavailable or its page format may have changed. Please try again later."
        ),
    }
end

-- Every public operation has the same failure contract, including malformed
-- HTML/JSON, changed selectors, and network-library exceptions. Never let an
-- unexpected server response unwind KOReader's event loop.
function M.bind(client, module, name, payload)
    return function(...)
        -- Resolve eligible checks before launching a worker. Authentication
        -- recovery and expired form contexts still request a fresh GET.
        if name == "getSessionStatus" then
            local fresh = select(2, ...)
            local cached = not fresh and Session.cachedStatus()
            if logger.isPerformance() then
                logger.perf("session: cache=%s", fresh and "bypass" or cached and "hit" or "miss")
            end
            if cached then return observeSessionResult(name, cached) end
        end
        local blocked = require("ao3lib.ao3.rate_limit").blocked()
        if blocked then return blocked end
        if name == "startLoggedInSession" or name == "endLoggedInSession" then
            Session.invalidateStatus()
            notifyAccountCaches("invalidate")
        end
        -- Load once in the parent so subsequent workers inherit the endpoint.
        local loaded, endpoints = pcall(require, module)
        if not loaded then return invalidResult(name, tostring(endpoints)) end
        local operation = endpoints[name]
        local Background = require("ao3lib.ao3.background")
        if not Session.inWorker() and Background.available() then
            return runWorker(client, Background, operation, name, payload, ...)
        end
        local ok, result = pcall(operation, ...)
        if not ok or type(result) ~= "table" or incomplete(result, payload) then
            return invalidResult(name, ok and "invalid result" or tostring(result))
        end
        if result.auth_required then Session.invalidateStatus() end
        if not result.success and type(result.error) ~= "string" then
            result.error = _("AO3 request failed. Please try again later.")
        end
        return observeSessionResult(name, result)
    end
end

return M
