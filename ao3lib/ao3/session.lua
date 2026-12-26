local Config = require("ao3lib.core.config")
local CookieJar = require("ao3lib.ao3.cookies")
local M = {}

local function trace(reason)
    local logger = package.loaded["ao3lib.core.logger"]
    if logger and logger.isPerformance() then logger.perf("session: reason=%s", reason) end
end

local cookies = {}
local in_worker, dirty = false, false
local STATUS_TTL = 30
local status, status_change
local revision = 0

-- The parent reads settings before forking. Nested requests in the child
-- share the same jar, including cookies received on redirects.
function M.loadCookies()
    if not in_worker then cookies = Config:readSetting("cookies", {}) or {} end
    return cookies
end

function M.inWorker()
    return in_worker
end

function M.beginWorker(snapshot)
    cookies = snapshot
    status_change = nil
    in_worker, dirty = true, false
end

function M.changedCookies()
    if dirty then return cookies end
end

function M.saveCookies(updated)
    cookies = updated
    if in_worker then
        dirty = true
    else
        Config:saveSetting("cookies", cookies)
    end
end

local function origin(url)
    return url:match("^(https?://[^/]+)")
end

function M:getCookies(custom_cookies, url)
    local jar = M.loadCookies()
    local header = {}
    for _, cookie in pairs(jar[origin(url)] or {}) do
        if CookieJar.matches(cookie, url) then header[#header + 1] = cookie.name .. "=" .. cookie.value end
    end
    for name, value in pairs(custom_cookies or {}) do
        header[#header + 1] = name .. "=" .. value
    end
    return table.concat(header, "; ")
end

-- Include path-scoped cookies too. A cookie scoped to /users may change
-- without appearing on a request to the homepage.
local function activeCookies(domain)
    local snapshot = {}
    for _, cookie in pairs(M.loadCookies()[origin(domain)] or {}) do
        if not CookieJar.expired(cookie) then
            snapshot[#snapshot + 1] = cookie.name .. "=" .. cookie.value .. ";" .. (cookie.path or cookie.Path or "/")
        end
    end
    table.sort(snapshot)
    return table.concat(snapshot, "\n")
end

-- Only remember a confirmed login. Never persist the account hint or
-- extend its lifetime on reads. Forked workers inherit the parent's copy.
function M.invalidateStatus()
    revision = revision + 1
    status, status_change = nil, false
end

function M.rememberStatus(result, checked_at)
    if not (result.success and result.logged_in and result.username) then return M.invalidateStatus() end
    local domain = Config:readSetting("AO3_domain")
    revision = revision + 1
    status = {
        username = result.username,
        checked_at = checked_at or os.time(),
        domain = domain,
        cookies = activeCookies(domain),
    }
    -- Keep cookie material out of the status update handed to the parent.
    status_change = { username = status.username, checked_at = status.checked_at }
end

function M.cachedStatus()
    if not status then return end
    local age = os.time() - status.checked_at
    local reason
    if age < 0 or age >= STATUS_TTL then
        reason = "expired"
    elseif status.domain ~= Config:readSetting("AO3_domain") then
        reason = "domain_changed"
    elseif status.cookies ~= activeCookies(status.domain) then
        reason = "cookies_changed"
    end
    if reason then
        trace(reason)
        M.invalidateStatus()
        return
    end
    return { success = true, logged_in = true, session_exists = true, username = status.username }
end

function M.statusRevision()
    return revision
end

function M.changedStatus()
    if status_change then M.cachedStatus() end
    return status_change
end

function M.applyStatus(change, expected_revision)
    if change == nil or expected_revision ~= revision then return end
    if not change then return M.invalidateStatus() end
    M.rememberStatus({ success = true, logged_in = true, username = change.username }, change.checked_at)
end

function M:setCookies(response_headers, request_url)
    local value = response_headers["set-cookie"]
    if not value then return end
    local domain = origin(request_url)
    local current = status and origin(status.domain) == domain and M.cachedStatus()
    for _, cookie in ipairs(CookieJar.parse(value, request_url)) do
        cookies[domain] = cookies[domain] or {}
        if CookieJar.expired(cookie) then
            if cookies[domain][cookie.name] then current = nil end
            cookies[domain][cookie.name] = nil
        else
            cookies[domain][cookie.name] = cookie
        end
    end
    M.saveCookies(cookies)
    return current and status.cookies ~= activeCookies(status.domain)
end

-- A normal page can rotate the session cookie after the homepage lookup.
-- Only carry the hint forward when the page confirms the same account.
function M.confirmRotation(body)
    if not status then return end
    -- A malformed navigation fragment should cost a cache miss, not the request.
    local ok, username, reason = pcall(require("ao3lib.ao3.user_parser").parseIdentity, body)
    if not ok or username ~= status.username then
        trace(not ok and "identity_parse_error" or username and "account_changed" or reason)
        return M.invalidateStatus()
    end
    trace("rotation_confirmed")
    M.rememberStatus({ success = true, logged_in = true, username = username }, status.checked_at)
end

function M.getDefaultHeaders()
    return {
        ["User-Agent"] = "Mozilla/5.0 (platform; rv:gecko-version) Gecko/gecko-trail Firefox/firefox-version",
        ["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        ["Accept-Language"] = "en-US,en;q=0.5",
        ["Sec-GPC"] = 1,
        ["Connection"] = "keep-alive",
        ["DNT"] = "1", -- Do Not Track
    }
end

return M
