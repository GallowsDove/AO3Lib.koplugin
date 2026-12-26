local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template
local Config = require("ao3lib.core.config")
local Parser = require("ao3lib.ao3.parser")
local WorkParser = require("ao3lib.ao3.work_parser")
local SeriesParser = require("ao3lib.ao3.series_parser")
local UserParser = require("ao3lib.ao3.user_parser")
local CollectionParser = require("ao3lib.ao3.collection_parser")
local BookmarkParser = require("ao3lib.ao3.bookmark_parser")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")

local function getAO3URL()
    return Config:readSetting("AO3_domain")
end

local AO3LibClient = {}

local function urlEncode(str)
    if str then
        str = str:gsub("([^%w%-%.%_%~])", function(c)
            return string.format("%%%02X", string.byte(c))
        end)
    end
    return str
end

local function pageQuery(parameters)
    local parts = {}
    for key, value in pairs(parameters) do
        if value then table.insert(parts, string.format("%s=%s", key, value)) end
    end
    return table.concat(parts, "&")
end

function AO3LibClient:requestAO3Token()
    logger.dbg("AO3Lib.koplugin: Requesting AO3 token...")
    local tokenRequestURL = getAO3URL() .. "/token_dispenser.json"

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

local function requireToken(client, message)
    local result = client:requestAO3Token()
    if not result.success then
        result.error = T(message or _("Failed to retrieve AO3 token: %1"), result.error or _("unknown error"))
    end
    return result
end

function AO3LibClient:startLoggedInSession(username, password, remember_me)
    local homepage_url = getAO3URL()

    local request_result = Http.get(Session, homepage_url)

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to access AO3 homepage. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local ao3_token = requireToken(self)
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

function AO3LibClient:endLoggedInSession()
    logger.dbg("AO3Lib.koplugin: Ending logged-in AO3 session...")
    local authenticity_token = requireToken(self, _("Failed to retrieve AO3 token for logout: %1"))
    if not authenticity_token.success then return authenticity_token end

    local logout_url = T("%1/users/logout", getAO3URL())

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

    local redirect_url =
        require("socket.url").absolute(getAO3URL(), request_result.response_headers["location"] or getAO3URL())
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
    local homepage_url = getAO3URL()
    local request_result, root = Http.getHTML(Session, homepage_url, { listing = "session" })

    if not request_result.success then return request_result end

    local status, page = UserParser.parseSession(root)
    Session.rememberStatus(status)
    return status, page
end

function AO3LibClient:getSessionStatus()
    logger.dbg("AO3Lib.koplugin: Checking AO3 session status...")
    local status = fetchSessionPage()
    return status
end

local function requireLogin(status, message, silent)
    if not status.success or status.logged_in then return status end
    return { success = false, auth_required = not silent, error = message }
end

local function checkedLogin(client, message)
    local status = client:getSessionStatus(true)
    if not status.success then
        status.error = T(_("Failed to check login status: %1"), status.error or _("unknown error"))
        return status
    end
    return requireLogin(status, message)
end

local function authenticatedForm(client, message, token_error)
    local status = checkedLogin(client, message)
    if not status.success then return status end
    local token = requireToken(client, token_error)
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

function AO3LibClient:getWorkMetadata(work_id)
    logger.dbg("AO3Lib.koplugin: Fetching metadata for work ID: " .. tostring(work_id))
    local url = T("%1/works/%2", getAO3URL(), work_id)

    local request_result, html_root =
        Http.getHTML(Session, url, { listing = "work_metadata", cookies = { view_adult = "true" } })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch work metadata. Status: %1"), request_result.status or _("unknown error")),
            status = request_result.status,
            retry_later = request_result.retry_later,
            retry_at = request_result.retry_at,
            response_headers = request_result.response_headers,
        }
    end

    local work_metadata = WorkParser.parseWorkPage(html_root)
    work_metadata.id = work_id

    return {
        success = true,
        work_metadata = work_metadata,
    }
end

function AO3LibClient:downloadEpub(source, filepath, allow_replace, before_commit, staging)
    return require("ao3lib.ao3.download").epub(source, filepath, allow_replace, before_commit, staging)
end

function AO3LibClient:searchByParameters(parameters, page_no)
    local page = page_no or 1 -- Default to the first page if no page is specified
    logger.dbg("AO3Lib.koplugin: Executing work search by parameters. Page no: " .. tostring(page_no))
    local query = {}

    -- Build the query string from the parameters
    for key, value in pairs(parameters) do
        if value == "" then
            table.insert(query, string.format("%s=", urlEncode(key))) -- Include empty parameters
        elseif type(value) == "table" then
            -- Handle nested parameters (e.g., include_work_search[character_ids][])
            for _, subValue in ipairs(value) do
                table.insert(query, string.format("%s=%s", urlEncode(key), urlEncode(subValue))) -- Encode [] as %5B%5D
            end
        else
            table.insert(query, string.format("%s=%s", urlEncode(key), urlEncode(value)))
        end
    end
    table.insert(query, "page=" .. page)
    local queryString = table.concat(query, "&")

    -- Construct the full URL
    local global_search = parameters.tag_id == nil or parameters.tag_id == ""
    local url = global_search and string.format("%s/works/search?commit=Search&%s", getAO3URL(), queryString)
        or string.format("%s/works?commit=Sort+and+Filter&%s", getAO3URL(), queryString)

    local response_result, root = Http.getHTML(Session, url, { listing = "works" })

    if not response_result.success then
        return {
            success = false,
            error = response_result.error or _("AO3 search request failed."),
        }
    end

    local works = WorkParser.parseWorkSearchResults(root)

    return {
        success = true,
        works = works,
    }
end

local function tagPath(tag_name)
    if type(tag_name) ~= "string" or not tag_name:find("%S") then return nil end
    local escaped = tag_name:gsub("/", "*s*"):gsub("&", "*a*"):gsub("%.", "*d*")
    return "/tags/" .. urlEncode(escaped) .. "/works"
end

local function favoriteTags(status, root, silent)
    status = requireLogin(status, _("Please sign in to view favorite tags."), silent)
    if not status.success then return status end
    local tags = require("ao3lib.ao3.favorite_tags").list(root, Parser.parseFromHTML)
    if not tags then return { success = false, error = _("AO3 returned an unexpected favorite-tags page.") } end
    return { success = true, tags = tags, username = status.username }
end

function AO3LibClient:getFavoriteTags(silent)
    local status, root = fetchSessionPage()
    return favoriteTags(status, root, silent)
end

function AO3LibClient:getFavoriteTagState(name)
    local path = tagPath(name)
    if not path then return { success = false, error = _("Invalid tag name.") } end
    local status = requireLogin(self:getSessionStatus(true), _("Please sign in to manage favorite tags."))
    if not status.success then return status end
    local result, root = Http.getHTML(Session, getAO3URL() .. path)
    if not result.success then return result end

    if Parser.isLoggedOut(root) then
        return { success = false, auth_required = true, error = _("Please sign in to manage favorite tags.") }
    end
    local form = require("ao3lib.ao3.favorite_tags").form(root, status.username)
    if not form then
        return {
            success = false,
            error = _("AO3 did not provide a favorite form for this tag. Only canonical tags can be favorited."),
        }
    end
    form.success = true
    form.username = status.username
    return form
end

function AO3LibClient:setFavoriteTag(name, want_favorite)
    local state = self:getFavoriteTagState(name)
    if not state.success then return state end
    if (state.favorite_id ~= nil) == want_favorite then return { success = true, favorited = want_favorite } end
    local token = self:requestAO3Token()
    if not token.success then return token end
    local data = { authenticity_token = token.token }
    if want_favorite then
        data["favorite_tag[tag_id]"] = state.tag_id
    else
        data._method = "delete"
    end

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers.Accept = "application/json, text/javascript, */*; q=0.01"
    headers["X-Requested-With"] = "XMLHttpRequest"
    headers["X-CSRF-Token"] = token.token
    local result, body = postAccountForm(getAO3URL() .. state.action, data, { headers = headers })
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

local function mutedUsers(status, silent)
    status = requireLogin(status, _("Please sign in to manage muted users."), silent)
    if not status.success then return status end
    local username = status.username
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
            getAO3URL() .. "/users/" .. username .. "/muted/users?page=" .. page,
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
    return { success = true, users = all, username = username }
end

function AO3LibClient:getMutedUsers(silent, fresh)
    return mutedUsers(self:getSessionStatus(fresh), silent)
end

-- Keep the parsed homepage inside the worker. Either list may fail independently.
function AO3LibClient:getAccountHighlights()
    local status, root = fetchSessionPage()
    if not status.success or not status.logged_in then
        return { success = false, error = status.error or _("Not signed in.") }
    end
    local tags_ok, favorites = pcall(favoriteTags, status, root, true)
    local users_ok, mutes = pcall(mutedUsers, status, true)
    return { success = true, favorites = tags_ok and favorites or nil, mutes = users_ok and mutes or nil }
end

function AO3LibClient:setMutedUser(name, want_muted)
    if type(name) ~= "string" or not name:match("^[%w_%-]+$") then
        return { success = false, error = _("Invalid AO3 username.") }
    end
    local list = self:getMutedUsers(false, true)
    if not list.success then return list end
    local existing
    for _, entry in ipairs(list.users) do
        if entry.name:lower() == name:lower() then
            existing = entry
            break
        end
    end
    if (existing ~= nil) == want_muted then return list end
    local base = "/users/" .. list.username .. "/muted/users"
    local confirm = want_muted and (base .. "/confirm_mute?muted_id=" .. urlEncode(name))
        or (base .. "/" .. existing.id .. "/confirm_unmute")
    local response, root = Http.getHTML(Session, getAO3URL() .. confirm)
    if not response.success then return response end
    local action = require("ao3lib.ao3.muted_users").confirm(root, base, not want_muted)
    if not action then return { success = false, error = _("AO3 did not provide the expected mute confirmation.") } end
    local token = self:requestAO3Token()
    if not token.success then return token end
    local fields = { authenticity_token = token.token }
    if not want_muted then fields._method = "delete" end

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    response = postAccountForm(getAO3URL() .. action, fields, { headers = headers })
    if not response.success then return response end
    local updated = self:getMutedUsers()
    if not updated.success then return updated end
    local found = false
    for _, entry in ipairs(updated.users) do
        if entry.name:lower() == name:lower() then found = true end
    end
    if found ~= want_muted then return { success = false, error = _("AO3 did not confirm the mute change.") } end
    return updated
end

function AO3LibClient:searchByTag(tag_name, sort_by, page_no)
    local page = page_no or 1
    logger.dbg(
        "AO3Lib.koplugin: Executing work search by tag: " .. tostring(tag_name) .. ", page no: " .. tostring(page_no)
    )
    local sort_column = sort_by or "revised_at"

    local path = tagPath(tag_name)
    if not path then return { success = false, error = _("Invalid tag name.") } end
    local url = getAO3URL() .. path .. T("?page=%1&work_search[sort_column]=%2", page, sort_column)

    local request_result, root = Http.getHTML(Session, url, { listing = "works" })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Search request failed. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local works = WorkParser.parseTagWorks(root, page)
    if not works then return { success = false, error = _("AO3 returned a different tag results page.") } end

    return {
        success = true,
        result_works = works,
    }
end

function AO3LibClient:searchForTags(search_query, tag_type)
    logger.dbg(
        "AO3Lib.koplugin: Executing tag search for query: "
            .. tostring(search_query)
            .. ", tag type: "
            .. tostring(tag_type)
    )
    if not search_query or search_query == "" then
        return {
            success = false,
            error = _("Tag search query cannot be empty"),
        }
    end

    tag_type = tag_type or "Fandom"

    local encoded_query = urlEncode(search_query)

    local url = string.format(
        "%s/tags/search?tag_search%%5Bname%%5D=%s&tag_search%%5Bfandoms%%5D=&tag_search%%5Btype%%5D=%s&tag_search%%5Bwrangling_status%%5D=canonical&tag_search%%5Bsort_column%%5D=uses&tag_search%%5Bsort_direction%%5D=desc&commit=Search+Tags",
        getAO3URL(),
        encoded_query,
        tag_type
    )

    local request_result, html_root = Http.getHTML(Session, url, { listing = "tag_search" })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("HTTP tag search request failed. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local fandoms = Parser.parseTagSearchResults(html_root)

    return {
        success = true,
        result_tags = fandoms,
    }
end

function AO3LibClient:getWorksFromSeries(series_id, page_no)
    logger.dbg(
        "AO3Lib.koplugin: Fetching works from series ID: " .. tostring(series_id) .. ", page no: " .. tostring(page_no)
    )
    page_no = page_no or 1
    local url = T("%1/series/%2?page=%3", getAO3URL(), series_id, page_no)

    local request_result, root = Http.getHTML(Session, url, { listing = page_no == 1 and "series" or "works" })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch series works. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local works = WorkParser.parseWorkSearchResults(root)
    if page_no == 1 then works.series_info = SeriesParser.parseSeriesDetails(root, series_id) end

    return {
        success = true,
        works = works,
    }
end

function AO3LibClient:getWorksFromCollection(collection_id, page_no)
    logger.dbg(
        "AO3Lib.koplugin: Fetching works from collection ID: "
            .. tostring(collection_id)
            .. ", page no: "
            .. tostring(page_no)
    )
    page_no = page_no or 1
    local url = T("%1/collections/%2/works?page=%3", getAO3URL(), collection_id, page_no)

    local request_result, root = Http.getHTML(Session, url, { listing = "works" })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch collection works. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local works = WorkParser.parseWorkSearchResults(root)

    return {
        success = true,
        works = works,
    }
end

function AO3LibClient:getBookmarksFromCollection(collection_id, page_no)
    if not tostring(collection_id or ""):match("^[%w_%-]+$") then
        return { success = false, error = _("Invalid collection ID.") }
    end
    page_no = tonumber(page_no) or 1
    if page_no < 1 or page_no % 1 ~= 0 then return { success = false, error = _("Invalid page.") } end
    local result, root = Http.getHTML(
        Session,
        getAO3URL() .. "/collections/" .. collection_id .. "/bookmarks?page=" .. page_no,
        { listing = "bookmarks" }
    )
    if not result.success then return { success = false, error = result.error } end
    return { success = true, works = BookmarkParser.parseUserBookmarks(root) }
end

function AO3LibClient:getCollectionInfo(collection_id)
    if not tostring(collection_id or ""):match("^[%w_%-]+$") then
        return { success = false, error = _("Invalid collection ID.") }
    end
    local response, root =
        Http.getHTML(Session, getAO3URL() .. "/collections/" .. collection_id, { listing = "collection" })
    if not response.success then return { success = false, error = response.error } end

    local info = CollectionParser.parseCollection(root, collection_id)
    if not info then return { success = false, error = _("AO3 returned an unexpected collection page.") } end
    return { success = true, collection = info }
end

function AO3LibClient:getWorksFromUserPage(username, pseud, category, fandom_id, page_no)
    local url
    if category == "gifts" then
        url = T("%1/users/%2/gifts", getAO3URL(), username)
    else
        url = T("%1/users/%2/pseuds/%3/%4", getAO3URL(), username, pseud, category)
    end

    page_no = page_no or 1

    logger.dbg(
        "AO3Lib.koplugin: Fetching works from user page. Username: "
            .. tostring(username)
            .. ", category: "
            .. tostring(category)
            .. (fandom_id and (", fandom ID: " .. tostring(fandom_id)) or "")
            .. ", page no: "
            .. tostring(page_no)
    )
    local parameters = { ["fandom_id"] = fandom_id, ["page"] = page_no }

    url = url .. "?" .. pageQuery(parameters)

    local request_result, root =
        Http.getHTML(Session, url, { listing = category == "bookmarks" and "bookmarks" or "works" })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch user works. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local works = nil

    if category == "bookmarks" then
        works = BookmarkParser.parseUserBookmarks(root)
    else
        works = WorkParser.parseWorkSearchResults(root)
    end

    return {
        success = true,
        works = works,
    }
end

function AO3LibClient:getWorksFromAccountHistory(marked_for_later, page_no)
    local login_status = requireLogin(
        self:getSessionStatus(),
        marked_for_later and _("User is not logged in. Please log in to access marked for later list.")
            or _("User is not logged in. Please log in to access account history.")
    )
    if not login_status.success then return login_status end

    local username = login_status.username

    local url

    url = T("%1/users/%2/readings", getAO3URL(), username)

    page_no = page_no or 1

    logger.dbg(
        "AO3Lib.koplugin: Fetching works from account history page. Username: "
            .. tostring(username)
            .. ", page no: "
            .. tostring(page_no)
    )
    local parameters = { ["show"] = marked_for_later and "to-read" or "", ["page"] = page_no }

    url = url .. "?" .. pageQuery(parameters)

    local request_result, root = Http.getHTML(Session, url, { listing = "works", require_login = true })

    if not request_result.success then
        request_result.error = request_result.error
            or T(_("Failed to fetch account history. Status: %1"), request_result.status or _("unknown error"))
        return request_result
    end
    return { success = true, works = WorkParser.parseAccountHistory(root) }
end

function AO3LibClient:getUserSeries(username, pseud, page_no)
    page_no = page_no or 1
    logger.dbg(
        "AO3Lib.koplugin: Fetching series for user: " .. tostring(username) .. ", page no: " .. tostring(page_no)
    )
    local url = T("%1/users/%2/pseuds/%3/series?page=%4", getAO3URL(), username, pseud, page_no)

    local request_result, root = Http.getHTML(Session, url, { listing = "series_list" })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch user series. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local series = SeriesParser.parseUserSeriesPage(root)
    local total_items, total_pages, next_page = Parser.listingPagination(root, page_no, "[Ss]eries")

    return {
        success = true,
        series = series,
        next_page = next_page,
        total_pages = total_pages,
        total_items = total_items,
    }
end

function AO3LibClient:getUserCollections(username, page_no)
    page_no = page_no or 1
    logger.dbg(
        "AO3Lib.koplugin: Fetching collections for user: " .. tostring(username) .. ", page no: " .. tostring(page_no)
    )
    local url = T("%1/users/%2/collections?page=%3", getAO3URL(), username, page_no)

    local request_result, root = Http.getHTML(Session, url, { listing = "collections" })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch user collections. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local collections = CollectionParser.parseUserCollectionsPage(root)
    local total_items, total_pages, next_page = Parser.listingPagination(root, page_no, "[Cc]ollections")

    return {
        success = true,
        collections = collections,
        total_items = total_items,
        total_pages = total_pages,
        next_page = next_page,
    }
end

function AO3LibClient:getUserData(username, pseud)
    local url = T("%1/users/%2/pseuds/%3", getAO3URL(), username, pseud)

    local request_result, root = Http.getHTML(Session, url, { listing = "profile" })

    if request_result.status == 404 then
        return {
            success = false,
            error = T(_("User '%1' not found."), username),
        }
    end

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch user data. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local user_data = UserParser.parseUserPage(root)
    user_data.username = username

    return {
        success = true,
        user_data = user_data,
    }
end

function AO3LibClient:getUserPseuds(username)
    local url = T("%1/users/%2/pseuds", getAO3URL(), username)

    local request_result, root = Http.getHTML(Session, url, { listing = "pseuds" })

    if request_result.status == 404 then
        return {
            success = false,
            error = T(_("User '%1' not found."), username),
        }
    end

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch user pseuds. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local pseuds = UserParser.parseUserPseuds(root)

    return {
        success = true,
        pseuds = pseuds,
    }
end

function AO3LibClient:getAccountPseudID(username)
    local url = T("%1/users/%2/pseuds/%2/edit", getAO3URL(), username)

    local request_result, root = Http.getHTML(Session, url)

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

function AO3LibClient:searchForUsers(search_query, page_no)
    logger.dbg(
        "AO3Lib.koplugin: Executing user search for query: "
            .. tostring(search_query)
            .. ", page no: "
            .. tostring(page_no)
    )
    if not search_query or search_query == "" then
        return {
            success = false,
            error = _("User search query cannot be empty"),
        }
    end

    page_no = page_no or 1

    local encoded_query = urlEncode(search_query)

    local url =
        string.format("%s/people/search?people_search%%5Bquery%%5D=%s&page=%d", getAO3URL(), encoded_query, page_no)

    local request_result, html_root = Http.getHTML(Session, url, { listing = "user_search" })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("HTTP user search request failed. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local users = UserParser.parseUserSearchResults(html_root)

    return {
        success = true,
        result_users = users,
    }
end

function AO3LibClient:searchForCollections(search_query)
    logger.dbg("AO3Lib.koplugin: Executing collection search for query: " .. tostring(search_query))
    if not search_query or search_query == "" then
        return {
            success = false,
            error = _("Collection search query cannot be empty"),
        }
    end

    local encoded_query = urlEncode(search_query)

    local url = string.format("%s/autocomplete/collection_title?term=%s", getAO3URL(), encoded_query)

    local headers = Session.getDefaultHeaders()
    headers["Accept"] = "application/json, text/javascript, */*; q=0.01"
    headers["X-Requested-With"] = "XMLHttpRequest"
    headers["Accept-Encoding"] = nil

    local request_result, results = Http.get(Session, url, { headers = headers })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error or T(
                _("HTTP collection search request failed. Status: %1"),
                request_result.status or _("unknown error")
            ),
        }
    end

    local json = require("dkjson")
    local success, collection_results = pcall(json.decode, results)

    if not success or type(collection_results) ~= "table" then
        return {
            success = false,
            error = _("Failed to parse collection search results."),
        }
    end

    return {
        success = true,
        collections = collection_results,
    }
end

function AO3LibClient:kudosWork(work_id)
    logger.dbg("AO3Lib.koplugin: Sending kudos to work. Work ID: " .. tostring(work_id))
    local login_status, authenticity_token = authenticatedForm(
        self,
        _("User must be logged in to kudos works."),
        _("Failed to retrieve AO3 token for kudos: %1")
    )
    if not login_status.success then return login_status end

    local kudos_url = T("%1/kudos.js", getAO3URL())

    local request_result = postAccountForm(kudos_url, {
        ["authenticity_token"] = authenticity_token,
        ["kudo[commentable_id]"] = tostring(work_id),
        ["kudo[commentable_type]"] = "Work",
    })

    if request_result.success and request_result.status == 201 then return { success = true } end

    if request_result.status == 422 then
        return {
            success = false,
            error = _("You have already left kudos here. :)"),
        }
    end

    if not request_result.success then return request_result end
    return {
        success = false,
        error = T(_("Failed to kudos work. Status: %1"), request_result.status or _("unknown error")),
    }
end

function AO3LibClient:getHiddenTags(work_id, kind)
    if not tostring(work_id):match("^%d+$") or (kind ~= "warnings" and kind ~= "freeforms") then
        return { success = false, error = _("Invalid tag request.") }
    end

    local headers = Session.getDefaultHeaders()
    headers.Accept = "text/javascript"
    -- Rails protects JavaScript GET responses from non-XHR requests too.
    headers["X-Requested-With"] = "XMLHttpRequest"
    local url = getAO3URL() .. "/tags/show_hidden.js?creation_type=Work&creation_id=" .. work_id .. "&tag_type=" .. kind
    local result, body = Http.get(Session, url, { headers = headers })
    if not result.success then return result end
    local fragment = require("ao3lib.ao3.hidden_tags").fragment(body, tostring(work_id), kind)
    if not fragment then
        return { success = false, error = _("AO3 did not return the hidden tags. Please try again later.") }
    end
    local tags = WorkParser.parseHiddenTags(fragment, kind)
    if #tags == 0 and fragment:find("%S") then
        return { success = false, error = _("AO3 returned unexpected tag data. Please try again later.") }
    end
    return { success = true, tags = tags }
end

function AO3LibClient:getComments(work_id, chapter_id, page_no, thread_id)
    local Comments = require("ao3lib.ao3.comments")
    local path = Comments.path(work_id, chapter_id)
    if thread_id then
        if not tostring(thread_id):match("^%d+$") then return { success = false, error = _("Invalid comment ID.") } end
        path = "/comments/" .. thread_id
    end
    if not path then return { success = false, error = _("Invalid work or chapter ID.") } end
    local page = math.max(1, math.floor(tonumber(page_no) or 1))
    local result, root = Http.getHTML(
        Session,
        getAO3URL() .. path .. "?show_comments=true&page=" .. page,
        { listing = thread_id and "comment_thread" or "comments", cookies = { view_adult = "true" } }
    )
    if not result.success then return result end

    local parsed = Comments.list(root, Parser.parseFromHTML, page, thread_id)
    if parsed then return parsed end
    if Parser.requiresLogin(root) then
        return { success = false, auth_required = true, error = _("Please sign in to read these comments.") }
    end
    return { success = false, error = _("AO3 returned an unexpected comments page. Please try again later.") }
end

function AO3LibClient:commentOnWork(content, work_id, chapter_id, parent_id)
    local Comments = require("ao3lib.ao3.comments")
    local path = Comments.path(work_id, chapter_id, parent_id)
    if not path then return { success = false, error = _("Invalid comment target.") } end
    if type(content) ~= "string" or not content:find("%S") then
        return { success = false, error = _("Comment content cannot be empty.") }
    end
    if #content:gsub("[\128-\191]", "") > 10000 then
        return { success = false, error = _("Comment exceeds 10,000 characters.") }
    end
    local status = requireLogin(self:getSessionStatus(true), _("Please sign in to comment."))
    if not status.success then return status end

    -- Using the dedicated new form makes accepted posts redirect to /comments/ID,
    -- including moderated posts. A redirect to login is never treated as success.
    local form_url = getAO3URL() .. path .. "/new"
    local fetched, root = Http.getHTML(Session, form_url, { cookies = { view_adult = "true" } })
    if not fetched.success then return fetched end

    local form = Comments.form(root, parent_id or chapter_id or work_id, path)
    if not form then
        return {
            success = false,
            error = _("AO3 did not provide a comment form. Commenting may be disabled or unavailable."),
        }
    end
    local data = {
        authenticity_token = form.token,
        ["comment[pseud_id]"] = form.pseud_id,
        ["comment[comment_content]"] = content,
        controller_name = "comments",
        commit = "Comment",
    }
    local headers = Session.getDefaultHeaders()

    headers.Referer = form_url
    local posted = postAccountForm(getAO3URL() .. path, data, { headers = headers, cookies = { view_adult = "true" } })
    local location = posted.response_headers and posted.response_headers.location
    local absolute = location and require("socket.url").absolute(getAO3URL(), location)
    local id = absolute and absolute:match("^" .. getAO3URL():gsub("(%W)", "%%%1") .. "/comments/(%d+)$")
    if posted.success and (posted.status == 302 or posted.status == 303) and id then
        return { success = true, comment_id = id }
    end
    if not posted.success then
        if not posted.auth_required then
            posted.submission_uncertain = true
            posted.error = T(
                _("%1 Check comments before trying again; it may already have been posted."),
                posted.error or _("Could not confirm the comment.")
            )
        end
        return posted
    end
    return {
        success = false,
        error = _("AO3 did not confirm the comment. Your text has been kept. Check comments before trying again."),
    }
end

function AO3LibClient:markForLaterWork(work_id, later_or_read)
    logger.dbg("AO3Lib.koplugin: Marking work. Work ID: " .. tostring(work_id))
    local login_status, authenticity_token = authenticatedForm(
        self,
        _("User must be logged in to mark work."),
        _("Failed to retrieve AO3 token for marking work: %1")
    )
    if not login_status.success then return login_status end

    -- Mark As Read True, Mark For Later False
    local mark_url = T("%1/works/%2/%3", getAO3URL(), work_id, later_or_read and "mark_as_read" or "mark_for_later")

    local request_result = postAccountForm(mark_url, {
        ["authenticity_token"] = authenticity_token,
        ["_method"] = "patch",
    })

    if not request_result.success then return request_result end
    if request_result.status == 302 then return { success = true } end

    return {
        success = false,
        error = T(_("Failed to mark work. Status: %1"), request_result.status or _("unknown error")),
    }
end

function AO3LibClient:setSubscription(kind, target_id, subscription_id)
    if kind ~= "Work" and kind ~= "Series" and kind ~= "User" then
        return { success = false, error = _("Invalid subscription type.") }
    end
    if
        (not subscription_id and not tostring(target_id):match("^%d+$"))
        or (subscription_id and not tostring(subscription_id):match("^%d+$"))
    then
        return { success = false, error = _("Invalid subscription ID.") }
    end

    local login_status, authenticity_token = authenticatedForm(self, _("User must be logged in to subscribe."))
    if not login_status.success then return login_status end

    local url
    local form

    if not subscription_id then
        url = T("%1/users/%2/subscriptions", getAO3URL(), login_status.username)

        form = {
            ["authenticity_token"] = authenticity_token,
            ["subscription[subscribable_id]"] = tostring(target_id),
            ["subscription[subscribable_type]"] = kind,
        }
    else
        url = T("%1/users/%2/subscriptions/%3", getAO3URL(), login_status.username, subscription_id)

        form = {
            ["authenticity_token"] = authenticity_token,
            ["_method"] = "delete",
        }
    end

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers["Accept"] = "application/json, text/javascript, */*; q=0.01"
    headers["X-Requested-With"] = "XMLHttpRequest"
    headers["X-CSRF-Token"] = authenticity_token

    local result, response_text = postAccountForm(url, form, { headers = headers })

    if not result.success then return result end
    if result.status == 201 then
        local json = require("dkjson")
        local decoded, __, err = json.decode(response_text)

        if type(decoded) == "table" and (type(decoded.item_id) == "number" or type(decoded.item_id) == "string") then
            return {
                success = true,
                subscription_id = tostring(decoded.item_id),
            }
        end

        return {
            success = false,
            error = _(
                "AO3 returned an invalid subscription response. Please check the subscription before trying again."
            ),
        }
    end
    if subscription_id and result.status == 200 then
        local decoded = require("dkjson").decode(response_text)
        if type(decoded) == "table" and type(decoded.item_success_message) == "string" then
            return { success = true }
        end
        return {
            success = false,
            error = _(
                "AO3 returned an unexpected unsubscribe response. Please refresh subscriptions before trying again."
            ),
        }
    end

    return {
        success = false,
        error = T(_("Failed to update subscription. Status: %1"), result.status or _("unknown error")),
    }
end

-- Preserve the existing reader integration.
function AO3LibClient:setWorkSubscription(work_id, subscription_id)
    return self:setSubscription("Work", work_id, subscription_id)
end

function AO3LibClient:getSubscriptionTarget(kind, value)
    local parser = require("ao3lib.ao3.subscriptions")
    local path = parser.target(kind, value)
    if not path then return { success = false, error = _("Invalid subscription target.") } end
    local status = requireLogin(self:getSessionStatus(true), _("Please sign in to manage subscriptions."))
    if not status.success then return status end
    local result, root = Http.getHTML(Session, getAO3URL() .. path)
    if not result.success then return result end
    local target = parser.form(root, kind)
    if not target then
        return {
            success = false,
            error = _("AO3 did not return a subscription form. This account or item may not support subscriptions."),
        }
    end
    target.success = true
    return target
end

function AO3LibClient:getSubscriptions(page_no, kind)
    local filters = { Work = "works", Series = "series", User = "users" }
    if kind and not filters[kind] then return { success = false, error = _("Invalid subscription filter.") } end
    local status = requireLogin(self:getSessionStatus(), _("Please sign in to view subscriptions."))
    if not status.success then return status end
    local page = math.max(1, math.floor(tonumber(page_no) or 1))
    local url = getAO3URL() .. "/users/" .. urlEncode(status.username) .. "/subscriptions?page=" .. page
    if kind then url = url .. "&type=" .. filters[kind] end
    local result, root = Http.getHTML(Session, url, { listing = "subscriptions", require_login = true })
    if not result.success then return result end
    return require("ao3lib.ao3.subscriptions").list(root, Parser.parseFromHTML, page)
        or {
            success = false,
            error = _("AO3 returned an unexpected subscriptions page. Please try again later."),
        }
end

-- Subscription lists include deleted items, which can still be unsubscribed.
function AO3LibClient:deleteSubscription(subscription_id)
    return self:setSubscription("Work", nil, subscription_id)
end

local function getBookmarkEntries(kind, id, page)
    if not tostring(id or ""):match("^%d+$") then
        return { success = false, error = kind == "work" and _("Invalid work ID.") or _("Invalid series ID.") }
    end
    page = tonumber(page) or 1
    if page < 1 or page % 1 ~= 0 then return { success = false, error = _("Invalid page.") } end
    local result, root = Http.getHTML(
        Session,
        getAO3URL() .. "/" .. (kind == "work" and "works" or "series") .. "/" .. id .. "/bookmarks?page=" .. page,
        { listing = "bookmark_entries" }
    )
    if not result.success then return { success = false, error = result.error } end
    local parsed = require("ao3lib.ao3.bookmark_entries").parse(root, Parser.parseFromHTML, page)
    return parsed or { success = false, error = _("AO3 returned an unexpected bookmark page.") }
end
function AO3LibClient:getWorkBookmarks(id, page)
    return getBookmarkEntries("work", id, page)
end
function AO3LibClient:getSeriesBookmarks(id, page)
    return getBookmarkEntries("series", id, page)
end

function AO3LibClient:getUsersWorkBookmark(work_id)
    logger.dbg("AO3Lib.koplugin: Fetching bookmark for work. Work ID: " .. tostring(work_id))

    local login_status = checkedLogin(self, _("User must be logged in to fetch bookmarks."))
    if not login_status.success then return login_status end

    local url = T("%1/works/%2/bookmarks", getAO3URL(), work_id)

    local result, root = Http.getHTML(Session, url)

    if not result.success then
        return {
            success = false,
            error = result.error or T(_("Failed to fetch bookmark. Status: %1"), result.status or _("unknown error")),
        }
    end

    local href, bookmark_id = BookmarkParser.formLink(root, work_id)
    if not href then
        return {
            success = false,
            error = T(_("Bookmark not found from this user for work ID: %1"), work_id),
        }
    end

    local bookmark_form_url = getAO3URL() .. href
    local result, root = Http.getHTML(Session, bookmark_form_url)

    if not result.success then
        return {
            success = false,
            error = result.error
                or T(_("Failed to fetch bookmark form. Status: %1"), result.status or _("unknown error")),
        }
    end

    local bookmark_data = BookmarkParser.parseUsersWorkBookmark(root)

    return {
        success = true,
        bookmark_data = bookmark_data,
        bookmark_id = bookmark_id,
    }
end

function AO3LibClient:getUsersSeriesBookmark(series_id)
    if not tostring(series_id or ""):match("^%d+$") then return { success = false, error = _("Invalid series ID.") } end
    local status = requireLogin(self:getSessionStatus(true), _("Please sign in to manage bookmarks."))
    if not status.success then return status end
    local result, root = Http.getHTML(Session, getAO3URL() .. "/series/" .. series_id)
    if not result.success then return { success = false, error = result.error } end

    local bookmark_data, bookmark_id = BookmarkParser.parseSeriesBookmark(root, series_id)
    if not bookmark_data then
        return { success = false, error = _("AO3 did not return a valid series bookmark form.") }
    end
    return { success = true, bookmark_id = bookmark_id, bookmark_data = bookmark_data }
end

function AO3LibClient:updateBookmark(work_id, bookmark_id, notes, tags, collections, private, rec, kind)
    logger.dbg("AO3Lib.koplugin: Updating bookmark. Work ID: " .. tostring(work_id))

    local login_status, authenticity_token = authenticatedForm(self, _("User must be logged in to edit bookmarks."))
    if not login_status.success then return login_status end

    local url
    local form_data = {
        ["authenticity_token"] = authenticity_token,
        ["bookmark[bookmarker_notes]"] = notes or "",
        ["bookmark[tag_string]"] = tags or "",
        ["bookmark[collection_names]"] = collections or "",
        ["bookmark[private]"] = private and "1" or "0",
        ["bookmark[rec]"] = rec and "1" or "0",
    }

    if bookmark_id then
        url = T("%1/bookmarks/%2", getAO3URL(), bookmark_id)
        form_data["_method"] = "put"
        form_data["commit"] = "Update"
    else
        url = T("%1/%2/%3/bookmarks", getAO3URL(), kind == "series" and "series" or "works", work_id)
        form_data["commit"] = "Create"

        local pseud_result = AO3LibClient:getAccountPseudID(login_status.username)

        if not pseud_result.success then
            return {
                success = false,
                error = T(_("Error: %1"), pseud_result.error),
            }
        end

        form_data["bookmark[pseud_id]"] = tostring(pseud_result.pseud_id)
    end

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers["X-CSRF-Token"] = authenticity_token

    local result, __, root = postAccountForm(url, form_data, { headers = headers })
    if not result.success then return result end
    if root then
        local error_message = BookmarkParser.formError(root)
        if error_message then
            return { success = false, error = T(_("Failed to update bookmark. Error message: %1"), error_message) }
        end
    end
    if result.status == 200 and not (root and root:select("#main")[1] and root:select(".notice")[1]) then
        return {
            success = false,
            unexpected_response = true,
            error = _("AO3 did not confirm the bookmark. Check your bookmarks before trying again."),
        }
    end
    if result.status == 302 or result.status == 200 then
        return {
            success = true,
            bookmark_id = result.response_headers
                and result.response_headers["location"]
                and result.response_headers["location"]:match("/bookmarks/(%d+)"),
        }
    end

    return {
        success = false,
        error = T(_("Failed to update bookmark. Status: %1"), result.status or _("unknown error")),
    }
end

function AO3LibClient:deleteBookmark(bookmark_id)
    logger.dbg("AO3Lib.koplugin: Deleting bookmark. Bookmark ID: " .. tostring(bookmark_id))

    local login_status, authenticity_token = authenticatedForm(self, _("User must be logged in to delete bookmarks."))
    if not login_status.success then return login_status end

    local url = T("%1/bookmarks/%2", getAO3URL(), bookmark_id)
    local form_data = {
        ["authenticity_token"] = authenticity_token,
        ["_method"] = "delete",
    }

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers["X-CSRF-Token"] = authenticity_token

    local result = postAccountForm(url, form_data, { headers = headers })
    if not result.success then return result end
    if result.status == 302 then return { success = true } end

    return {
        success = false,
        error = T(_("Failed to update bookmark. Status: %1"), result.status or _("unknown error")),
    }
end

local payloads = {
    getFavoriteTags = "tags",
    getMutedUsers = "users",
    getHiddenTags = "tags",
    getComments = "comments",
    getWorkBookmarks = "bookmarks",
    getSeriesBookmarks = "bookmarks",
    getSubscriptions = "subscriptions",
    getUserData = "user_data",
    getWorkMetadata = "work_metadata",
    searchByParameters = "works",
    searchByTag = "result_works",
    searchForTags = "result_tags",
    getWorksFromSeries = "works",
    getWorksFromCollection = "works",
    getBookmarksFromCollection = "works",
    getCollectionInfo = "collection",
    getWorksFromUserPage = "works",
    getWorksFromAccountHistory = "works",
    getUserSeries = "series",
    getUserCollections = "collections",
    getUserPseuds = "pseuds",
    searchForUsers = "result_users",
    searchForCollections = "collections",
    getUsersWorkBookmark = "bookmark_data",
    getUsersSeriesBookmark = "bookmark_data",
}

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
    if name == "getSessionStatus" then
        notifyAccountCaches("observeSession", result)
    elseif name == "startLoggedInSession" and result.success then
        local favorites = package.loaded["ao3lib.ao3.favorite_cache"]
        if favorites then favorites.ensure() end
    end
    return result
end

-- Every public operation has the same failure contract, including malformed
-- HTML/JSON, changed selectors, and network-library exceptions. Never let an
-- unexpected server response unwind KOReader's event loop.
for name, operation in pairs(AO3LibClient) do
    AO3LibClient[name] = function(...)
        -- Resolve read-only checks before launching a worker. Authentication
        -- recovery and submission preflights explicitly request a fresh GET.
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
        local Background = require("ao3lib.ao3.background")
        if not Session.inWorker() and Background.available() then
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
                    result =
                        require("ao3lib.ao3.download").epub(args[2], args[3], args[4], nil, download.path, progress)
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
            if domain == getAO3URL() and revision == Session.statusRevision() then
                local discard_cookies = packet.cookies and Background.isDetached()
                if packet.cookies and not discard_cookies then Session.saveCookies(packet.cookies) end
                if not discard_cookies or packet.status_change == false then
                    Session.applyStatus(packet.status_change, revision)
                end
            end
            local result = packet.result
            if type(result) ~= "table" then
                return { success = false, error = _("AO3 returned an unexpected response.") }
            end
            if download and result.success then result = download.commit(result) end
            local payload = payloads[name]
            if result.success and payload and type(result[payload]) ~= "table" then
                return { success = false, unexpected_response = true, error = _("AO3 returned incomplete data.") }
            end
            if result.auth_required then Session.invalidateStatus() end
            if result.auth_required and not Background.isDetached() and not AO3LibClient.recovering_auth then
                AO3LibClient.recovering_auth = true
                local ok, authenticated = pcall(require("ao3lib.ui.auth").recover, AO3LibClient)
                if ok and authenticated then
                    local retried, value = pcall(AO3LibClient[name], unpack(args, 1, args.n))
                    AO3LibClient.recovering_auth = nil
                    if not retried then error(value, 0) end
                    return value
                end
                AO3LibClient.recovering_auth = nil
                if not ok then error(authenticated, 0) end
            end
            return observeSessionResult(name, result)
        end
        local ok, result = pcall(operation, ...)
        local payload = payloads[name]
        if not ok or type(result) ~= "table" or (result.success and payload and type(result[payload]) ~= "table") then
            logger.warn("AO3Lib: operation failed", name, ok and "invalid result" or tostring(result))
            return {
                success = false,
                unexpected_response = true,
                error = _(
                    "AO3 returned an unexpected response. The site may be unavailable or its page format may have changed. Please try again later."
                ),
            }
        end
        if result.auth_required then Session.invalidateStatus() end
        if not result.success and type(result.error) ~= "string" then
            result.error = _("AO3 request failed. Please try again later.")
        end
        return observeSessionResult(name, result)
    end
end

return AO3LibClient
