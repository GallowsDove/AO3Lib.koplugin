local Config = require("ao3lib.core.config")
local CookieJar = require("ao3lib.ao3.cookies")
local M = {}

local cookies = {}
local in_worker, dirty = false, false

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

function M:setCookies(response_headers, request_url)
    local value = response_headers["set-cookie"]
    if not value then return end
    local domain = origin(request_url)
    for _, cookie in ipairs(CookieJar.parse(value, request_url)) do
        cookies[domain] = cookies[domain] or {}
        if CookieJar.expired(cookie) then
            cookies[domain][cookie.name] = nil
        else
            cookies[domain][cookie.name] = cookie
        end
    end
    M.saveCookies(cookies)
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
