local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template
local Parser = require("ao3lib.ao3.parser")
local UserParser = require("ao3lib.ao3.user_parser")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")
local Shared = require("ao3lib.ao3.client.shared")

local M = {}

function M:requestAO3Token()
    logger.dbg("AO3Lib.koplugin: Requesting AO3 token...")
    local tokenRequestURL = Shared.getAO3URL() .. "/token_dispenser.json"

    local headers = Session.getDefaultHeaders()
    headers["Accept"] = "application/json, text/javascript, */*; q=0.01"
    headers["Accept-Encoding"] = nil

    local request_result, html_body = Http.get(Session, tokenRequestURL, { headers = headers })

    if not request_result.success then return request_result end

    local json = require("dkjson")
    local success, token_data = pcall(json.decode, html_body)

    if not success then
        return {
            success = false,
            error = _("Failed to parse AO3 token response."),
        }
    end

    if type(token_data) == "table" and type(token_data.token) == "string" and token_data.token ~= "" then
        return {
            success = true,
            token = token_data.token,
        }
    else
        return {
            success = false,
            error = _("AO3 token not found in response."),
        }
    end
end

function M:startLoggedInSession(username, password, remember_me)
    local homepage_url = Shared.getAO3URL()

    local request_result = Http.get(Session, homepage_url)

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to access AO3 homepage. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local ao3_token = Shared.requireToken(self)
    if not ao3_token.success then return ao3_token end

    local request_result = Http.postForm(Session, homepage_url .. "/users/login", {
        ["authenticity_token"] = ao3_token.token,
        ["user[login]"] = username,
        ["user[password]"] = password,
        ["user[remember_me]"] = remember_me == false and "0" or "1",
        ["commit"] = "Log In",
    })

    if not request_result.success or request_result.status ~= 302 then
        return {
            success = false,
            error = request_result.error
                or T(_("Login failed. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local redirect_url =
        require("socket.url").absolute(homepage_url, request_result.response_headers["location"] or homepage_url)

    local request_result, body_content = Http.get(Session, redirect_url)

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to complete login redirect. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    if body_content:find('<body[^>]*class="[^"]*logged%-in[^"]*"') then
        return {
            success = true,
        }
    else
        return {
            success = false,
            error = _("Login failed. Please check your credentials."),
        }
    end
end

function M:endLoggedInSession()
    logger.dbg("AO3Lib.koplugin: Ending logged-in AO3 session...")
    local authenticity_token = Shared.requireToken(self, _("Failed to retrieve AO3 token for logout: %1"))
    if not authenticity_token.success then return authenticity_token end

    local logout_url = T("%1/users/logout", Shared.getAO3URL())

    local request_result = Http.postForm(Session, logout_url, {
        ["_method"] = "delete",
        ["authenticity_token"] = authenticity_token.token,
    })

    if not request_result.success or request_result.status ~= 302 then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to perform logout request. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local redirect_url = require("socket.url").absolute(
        Shared.getAO3URL(),
        request_result.response_headers["location"] or Shared.getAO3URL()
    )
    local request_result, body_content = Http.get(Session, redirect_url)
    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to complete logout redirect. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    if body_content:find('<body[^>]*class="[^"]*logged%-out[^"]*"') then
        return {
            success = true,
        }
    else
        return {
            success = false,
            error = _("Logout may have failed; still appears to be logged in."),
        }
    end
end

local function fetchSessionPage()
    local homepage_url = Shared.getAO3URL()
    local request_result, root = Http.getHTML(Session, homepage_url, { listing = "session" })

    if not request_result.success then return request_result end

    local status, page = UserParser.parseSession(root)
    Session.rememberStatus(status)
    return status, page
end

function M:getSessionStatus()
    logger.dbg("AO3Lib.koplugin: Checking AO3 session status...")
    local status = fetchSessionPage()
    return status
end

local function favoriteTags(status, root, silent)
    status = Shared.requireLogin(status, _("Please sign in to view favorite tags."), silent)
    if not status.success then return status end
    local tags = require("ao3lib.ao3.favorite_tags").list(root, Parser.parseFromHTML)
    if not tags then return { success = false, error = _("AO3 returned an unexpected favorite-tags page.") } end
    return { success = true, tags = tags, username = status.username }
end

function M:getFavoriteTags(silent)
    local status, root = fetchSessionPage()
    return favoriteTags(status, root, silent)
end

-- Recheck the account before writing, even when reusing local state.
local function accountChanged()
    return { success = false, error = _("The active AO3 account changed. Please reopen the menu.") }
end

local function recent(state, ttl)
    if not state or not state.success or state.domain ~= Shared.getAO3URL() or not state.fetched_at then
        return false
    end
    local age = os.time() - state.fetched_at
    return age >= 0 and age < (ttl or 30)
end

function M:getFavoriteTagState(name)
    local path = Shared.tagPath(name)
    if not path then return { success = false, error = _("Invalid tag name.") } end
    local result, root, identity = Http.getHTML(
        Session,
        Shared.getAO3URL() .. path,
        { listing = "favorite_form", require_login = true, identity = true }
    )
    if not result.success then return result end

    if Parser.isLoggedOut(root) then
        return { success = false, auth_required = true, error = _("Please sign in to manage favorite tags.") }
    end
    local username = identity
    if not username then
        local status = Shared.checkedLogin(self, _("Please sign in to manage favorite tags."))
        if not status.success then return status end
        username = status.username
    end
    local form, token = require("ao3lib.ao3.favorite_tags").form(root, username)
    if not form then
        return {
            success = false,
            error = _("AO3 did not provide a favorite form for this tag. Only canonical tags can be favorited."),
        }
    end
    form.success = true
    form.username = username
    form.form_state = Shared.formState(username, form.action, token)
    form.name, form.domain, form.fetched_at = name, Shared.getAO3URL(), os.time()
    return form
end

function M:setFavoriteTag(name, want_favorite, state)
    if recent(state) and state.name == name then
        local base = "/users/" .. state.username .. "/favorite_tags"
        if state.action ~= (state.favorite_id and base .. "/" .. state.favorite_id or base) then
            return { success = false, error = _("Invalid favorite tag action.") }
        end
    else
        local previous = state
        state = self:getFavoriteTagState(name)
        if previous and state.success and (previous.domain ~= state.domain or previous.username ~= state.username) then
            return accountChanged()
        end
    end
    if not state.success then return state end
    if (state.favorite_id ~= nil) == want_favorite then return { success = true, favorited = want_favorite } end
    local status, token = Shared.authenticatedForm(
        self,
        _("Please sign in to continue."),
        { expected_user = state.username, state = state.form_state, action = state.action }
    )
    if not status.success then return status end
    local data = { authenticity_token = token }
    if want_favorite then
        data["favorite_tag[tag_id]"] = state.tag_id
    else
        data._method = "delete"
    end

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers.Accept = "application/json, text/javascript, */*; q=0.01"
    headers["X-Requested-With"] = "XMLHttpRequest"
    headers["X-CSRF-Token"] = token
    local result, body = Shared.postAccountForm(Shared.getAO3URL() .. state.action, data, { headers = headers })
    if not result.success then
        if result.status == 422 then
            return {
                success = false,
                error = _(
                    "AO3 rejected the favorite. Check that the tag is canonical and the account has fewer than 20 favorites."
                ),
            }
        end
        return result
    end
    local decoded = require("dkjson").decode(body)
    if
        type(decoded) ~= "table"
        or (want_favorite and (result.status ~= 201 or not decoded.item_id))
        or (not want_favorite and (result.status ~= 200 or not decoded.item_success_message))
    then
        return {
            success = false,
            error = _("AO3 returned an unexpected response. Check your favorites before retrying."),
        }
    end
    return { success = true, favorited = want_favorite }
end

local function muteList(username, users)
    return { success = true, users = users, username = username, domain = Shared.getAO3URL(), fetched_at = os.time() }
end

local function fetchMutedUsers(username, silent)
    if not username or not username:match("^[%w_%-]+$") then
        return { success = false, error = _("Invalid account name.") }
    end
    local all, page, seen = {}, 1, {}
    repeat
        if seen[page] or page > 200 then
            return { success = false, error = _("AO3 returned invalid mute-list pagination.") }
        end
        seen[page] = true
        local result, root = Http.getHTML(
            Session,
            Shared.getAO3URL() .. "/users/" .. username .. "/muted/users?page=" .. page,
            { listing = "mutes", require_login = not silent }
        )
        if not result.success then return result end
        local entries, next_page = require("ao3lib.ao3.muted_users").page(root, username)
        if not entries then return { success = false, error = _("AO3 returned an unexpected muted-users page.") } end
        for _, entry in ipairs(entries) do
            all[#all + 1] = entry
        end
        page = next_page
    until not page
    return muteList(username, all)
end

local function mutedUsers(status, silent)
    status = Shared.requireLogin(status, _("Please sign in to manage muted users."), silent)
    if not status.success then return status end
    return fetchMutedUsers(status.username, silent)
end

function M:getMutedUsers(silent, fresh)
    return mutedUsers(self:getSessionStatus(fresh), silent)
end

-- Keep the parsed homepage inside the worker. Either list may fail independently.
function M:getAccountHighlights()
    local status, root = fetchSessionPage()
    if not status.success or not status.logged_in then
        return { success = false, error = status.error or _("Not signed in.") }
    end
    local tags_ok, favorites = pcall(favoriteTags, status, root, true)
    local users_ok, mutes = pcall(mutedUsers, status, true)
    return { success = true, favorites = tags_ok and favorites or nil, mutes = users_ok and mutes or nil }
end

function M:setMutedUser(name, want_muted, list)
    if type(name) ~= "string" or not name:match("^[%w_%-]+$") then
        return { success = false, error = _("Invalid AO3 username.") }
    end
    local Muted = require("ao3lib.ao3.muted_users")
    local known = Session.cachedStatus() or list
    if known and Muted.isSelf(name, known.username) then
        return { success = false, error = _("You cannot mute yourself.") }
    end
    local reuse = recent(list, require("ao3lib.ao3.account_cache").ttl)
    if not reuse then
        local previous = list
        list = self:getMutedUsers(false, true)
        if previous and list.success and (previous.domain ~= list.domain or previous.username ~= list.username) then
            return accountChanged()
        end
    end
    if not list.success then return list end
    if Muted.isSelf(name, list.username) then return { success = false, error = _("You cannot mute yourself.") } end
    local existing = Muted.find(list.users, name)
    if (existing ~= nil) == want_muted then return list end
    local base = "/users/" .. list.username .. "/muted/users"
    local confirm = want_muted and (base .. "/confirm_mute?muted_id=" .. Shared.urlEncode(name))
        or (base .. "/" .. existing.id .. "/confirm_unmute")
    local response, root, username = Http.getHTML(
        Session,
        Shared.getAO3URL() .. confirm,
        { listing = "mute_form", require_login = true, identity = reuse }
    )
    if not response.success then return response end
    local action, form_token = Muted.confirm(root, base, not want_muted)
    if not action or (not want_muted and action:match("^([^?]+)") ~= base .. "/" .. existing.id) then
        return { success = false, error = _("AO3 did not provide the expected mute confirmation.") }
    end
    -- The signed-in page and account-scoped form must agree with the
    -- original list. Unknown navigation falls back to a live login check.
    if reuse then
        if username then
            if username ~= list.username then return accountChanged() end
        else
            local status = Shared.checkedLogin(self, _("Please sign in to continue."), list.username)
            if not status.success then return status end
        end
    end
    if not form_token or form_token == "" then
        local token = self:requestAO3Token()
        if not token.success then return token end
        form_token = token.token
    end
    local fields = { authenticity_token = form_token }
    if not want_muted then fields._method = "delete" end

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    local posted, __, page = Shared.postAccountForm(Shared.getAO3URL() .. action, fields, { headers = headers })
    if not posted.success then return posted end
    -- Only a complete, account-specific list can establish the new state
    -- and supply the ID needed for a later unmute. Redirects prove neither.
    if
        page
        and not page:select("ol.pagination")[1]
        and not page:select(".error")[1]
        and UserParser.parseSession(page).username == list.username
    then
        local users = Muted.page(page, list.username)
        if users and (Muted.find(users, name) ~= nil) == want_muted then return muteList(list.username, users) end
    end
    -- Verify against the same account's list. A failed verification must
    -- never trigger authentication recovery that repeats the completed POST.
    local updated = fetchMutedUsers(list.username, false)
    if not updated.success then
        updated.auth_required = nil
        return updated
    end
    if (Muted.find(updated.users, name) ~= nil) ~= want_muted then
        return { success = false, error = _("AO3 did not confirm the mute change.") }
    end
    return updated
end

function M:getAccountPseudID(username)
    local url = T("%1/users/%2/pseuds/%2/edit", Shared.getAO3URL(), username)

    local request_result, root = Http.getHTML(Session, url, { listing = "pseud_form", require_login = true })

    if request_result.status == 404 then
        return {
            success = false,
            error = T(_("Pseud edit page for '%1' not found."), username),
        }
    end

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch account pseud ID. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local pseud_id = UserParser.parseAccountPseudID(root)

    if not pseud_id then
        return {
            success = false,
            error = _("Failed to parse account pseud ID"),
        }
    end

    return {
        success = true,
        pseud_id = pseud_id,
    }
end

return M
