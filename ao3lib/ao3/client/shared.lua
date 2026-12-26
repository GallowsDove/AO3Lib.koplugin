local _ = require("gettext")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template
local Config = require("ao3lib.core.config")
local Parser = require("ao3lib.ao3.parser")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")

local function getAO3URL()
    return Config:readSetting("AO3_domain")
end

local function urlEncode(str)
    if str then
        str = str:gsub("([^%w%-%.%_%~])", function(c)
            return string.format("%%%02X", string.byte(c))
        end)
    end
    return str
end

local function tagPath(tag_name)
    if type(tag_name) ~= "string" or not tag_name:find("%S") then return nil end
    local escaped = tag_name:gsub("/", "*s*"):gsub("&", "*a*"):gsub("%.", "*d*")
    return "/tags/" .. urlEncode(escaped) .. "/works"
end

local function requireToken(client, message)
    local result = client:requestAO3Token()
    if not result.success then
        result.error = T(message or _("Failed to retrieve AO3 token: %1"), result.error or _("unknown error"))
    end
    return result
end

local function requireLogin(status, message, silent)
    if not status.success or status.logged_in then return status end
    return { success = false, auth_required = not silent, error = message }
end

local function checkedLogin(client, message, expected_user, allow_cached)
    local status = client:getSessionStatus(not allow_cached)
    if not status.success then
        status.error = T(_("Failed to check login status: %1"), status.error or _("unknown error"))
        return status
    end
    if status.logged_in and expected_user and status.username ~= expected_user then
        return { success = false, error = _("The active AO3 account changed. Please reopen the menu.") }
    end
    return requireLogin(status, message)
end

-- Keep form credentials out of persisted work metadata. Only navigation
-- from the form page itself can authorize skipping the next login check.
local function formState(username, action, token)
    local state = { domain = getAO3URL(), username = username, action = action }
    if username then
        Session.rememberStatus({ success = true, logged_in = true, username = username })
        state.revision = Session.statusRevision()
        state.token = token
    end
    return state
end

local function authenticatedForm(client, message, options)
    local state, expected_user = options.state, options.expected_user
    if state and state.domain ~= getAO3URL() then
        return { success = false, error = _("The AO3 domain changed. Please reopen the menu.") }
    end
    local status
    if state and state.revision == Session.statusRevision() and state.username == expected_user then
        status = Session.cachedStatus()
        if status and status.username ~= expected_user then status = nil end
        if status and state.action == options.action and state.token and state.token ~= "" then
            return status, state.token, true
        end
    end
    status = status or checkedLogin(client, message, expected_user, options.allow_cached)
    if not status.success then return status end
    local token = requireToken(client, options.token_error)
    if not token.success then return token end
    return status, token.token
end

-- Only explicit login responses should trigger authentication recovery.
-- Preserve transport failures and backoff headers without replaying a POST.
local function postAccountForm(url, data, options)
    local result, body = Http.postForm(Session, url, data, options)
    if not result.success then return result end
    local root, login_required
    if result.status >= 300 and result.status < 400 then
        local location = result.response_headers.location
        local origin = getAO3URL()
        local path = type(location) == "string" and location or ""
        if path:sub(1, #origin) == origin then path = path:sub(#origin + 1) end
        if not path:match("^/[^/]") and path ~= "/" then
            return { success = false, unexpected_response = true, error = _("AO3 returned an unexpected redirect.") }
        end
        path = path:gsub("[?#].*$", "")
        login_required = path:match("^/users/login/?$")
    elseif result.status == 200 and body:match("^%s*<") then
        root = Parser.parseHTML(body)
        login_required = Parser.requiresLogin(root)
    end
    if login_required then return { success = false, auth_required = true, error = _("Please log in to continue.") } end
    return result, body, root
end

return {
    getAO3URL = getAO3URL,
    urlEncode = urlEncode,
    tagPath = tagPath,
    requireToken = requireToken,
    requireLogin = requireLogin,
    checkedLogin = checkedLogin,
    formState = formState,
    authenticatedForm = authenticatedForm,
    postAccountForm = postAccountForm,
}
