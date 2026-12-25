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

local function getAO3URL()
    return Config:readSetting("AO3_domain")
end

local AO3LibClient = {}

local HTTPQueryHandler = {}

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

    local headers = HTTPQueryHandler:getDefaultHeaders()
    headers["Accept"] = "application/json, text/javascript, */*; q=0.01"
    headers["Accept-Encoding"] = nil

    local request_result, html_body = Http.get(HTTPQueryHandler, tokenRequestURL, { headers = headers })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to request AO3 token. Status: %1"), request_result.status or _("unknown error")),
        }
    end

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
    if result.success then return result end
    return {
        success = false,
        error = T(message or _("Failed to retrieve AO3 token: %1"), result.error or _("unknown error")),
    }
end

function AO3LibClient:startLoggedInSession(username, password, remember_me)
    local homepage_url = getAO3URL()

    local request_result = Http.get(HTTPQueryHandler, homepage_url)

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to access AO3 homepage. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local ao3_token = requireToken(self)
    if not ao3_token.success then return ao3_token end

    local request_result = Http.postForm(HTTPQueryHandler, homepage_url .. "/users/login", {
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

    local request_result, body_content = Http.get(HTTPQueryHandler, redirect_url)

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

    local request_result = Http.postForm(HTTPQueryHandler, logout_url, {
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
    local request_result, body_content = Http.get(HTTPQueryHandler, redirect_url)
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
    local request_result, root = Http.getHTML(HTTPQueryHandler, homepage_url)

    if not request_result.success then return request_result end

    return UserParser.parseSession(root)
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
    local status = client:getSessionStatus()
    if not status.success then
        return {
            success = false,
            error = T(_("Failed to check login status: %1"), status.error or _("unknown error")),
        }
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

function AO3LibClient:getWorkMetadata(work_id)
    logger.dbg("AO3Lib.koplugin: Fetching metadata for work ID: " .. tostring(work_id))
    local url = T("%1/works/%2", getAO3URL(), work_id)

    local request_result, html_root = Http.getHTML(HTTPQueryHandler, url, { cookies = { view_adult = "true" } })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch work metadata. Status: %1"), request_result.status or _("unknown error")),
            status = request_result.status,
            retry_later = request_result.retry_later,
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

local function downloadNative(self, download_link, filepath, allow_replace, before_commit, staging)
    if type(download_link) ~= "string" or not download_link:match("^https?://") then
        return { success = false, error = _("Invalid or missing EPUB download URL.") }
    end
    local function occupied()
        if allow_replace ~= false then return false end
        local lfs = require("libs/libkoreader-lfs")
        return (lfs.symlinkattributes or lfs.attributes)(filepath, "mode") ~= nil
    end
    if occupied() then
        return {
            success = false,
            error = _("The destination is already occupied. Please retry the download to choose a new filename."),
        }
    end
    -- Write beside the destination, then rename only a complete ZIP download.
    -- A 503 page or interrupted update must never truncate an existing book.
    local partial, temp_err = staging
    if not partial then
        partial, temp_err = require("ao3lib.core.tempfile").reserve(filepath .. ".ao3-")
    end
    if not partial then
        return { success = false, error = T(_("Could not create EPUB download: %1"), tostring(temp_err)) }
    end
    local file, err = io.open(partial, "wb")
    if not file then
        os.remove(partial)
        return { success = false, error = T(_("Could not create EPUB download: %1"), tostring(err)) }
    end
    local request = {
        url = download_link,
        stream = true,
        download_timeout = true,
        headers = { ["Accept"] = "application/epub+zip" },
        sink = function(chunk)
            return file:write(chunk)
        end,
        reset_sink = function()
            file:close()
            file = assert(io.open(partial, "wb"))
        end,
    }
    if HTTPQueryHandler.progress then HTTPQueryHandler.progress(_("Downloading the EPUB from AO3…")) end
    local ok, result = pcall(HTTPQueryHandler.performHTTPRequest, HTTPQueryHandler, request)
    local close_ok, closed, close_err = pcall(file.close, file)
    if not ok or not result.success or not close_ok or not closed then
        os.remove(partial)
        return {
            success = false,
            error = ok and (result.error or tostring(close_err)) or _("EPUB download failed. Please try again later."),
            status = ok and result.status or nil,
            retry_later = not ok or result.retry_later,
            response_headers = ok and result.response_headers or nil,
        }
    end
    local check = io.open(partial, "rb")
    local signature = check and check:read(4)
    if check then check:close() end
    local reader
    local valid, is_epub = pcall(function()
        if signature ~= "PK\003\004" then return false end
        reader = require("ffi/archiver").Reader:new()
        if not reader:open(partial) then return false end
        for _ in reader:iterate() do
        end
        return reader.entries["META-INF/container.xml"]
            and reader.entries.mimetype
            and reader:extractToMemory("mimetype") == "application/epub+zip"
    end)
    if reader then pcall(function()
        reader:close()
    end) end
    if not valid or not is_epub then
        os.remove(partial)
        return {
            success = false,
            retry_later = true,
            error = _(
                "AO3 did not return an EPUB file. It may be unavailable or require login. Please try again later."
            ),
        }
    end
    if staging then return { success = true, staged = partial } end
    if occupied() then
        os.remove(partial)
        return {
            success = false,
            error = _("The destination became occupied during the download. Please retry to choose a new filename."),
        }
    end
    if before_commit then
        local checked, allowed, reason = pcall(before_commit)
        if not checked or not allowed then
            os.remove(partial)
            return {
                success = false,
                error = checked and (reason or _("The work changed during download.")) or tostring(allowed),
            }
        end
    end
    local renamed, rename_err = os.rename(partial, filepath)
    if not renamed then
        os.remove(partial)
        return { success = false, error = T(_("Could not save EPUB: %1"), tostring(rename_err)) }
    end
    return { success = true, filepath = filepath }
end

-- A metadata table opts into HTML fallback; URL-only callers retain native behavior.
function AO3LibClient:downloadEpub(source, filepath, allow_replace, before_commit, staging)
    if type(source) ~= "table" then
        return downloadNative(self, source, filepath, allow_replace, before_commit, staging)
    end
    local native = downloadNative(self, source.epub_link, filepath, allow_replace, before_commit, staging)
    if native.success or not Config:readSetting("html_download_fallback", false) or not source.html_link then
        return native
    end
    if HTTPQueryHandler.progress then HTTPQueryHandler.progress(_("Downloading the HTML from AO3…")) end
    local partial, temp_err = staging
    if not partial then
        partial, temp_err = require("ao3lib.core.tempfile").reserve(filepath .. ".ao3-")
    end
    if not partial then
        return { success = false, error = T(_("Could not create EPUB download: %1"), tostring(temp_err)) }
    end
    local fetch_failure
    local function fetch(url, is_image)
        assert(type(url) == "string" and url:match("^https?://"), _("Invalid HTML or image URL"))
        local chunks, size = {}, 0
        local result = HTTPQueryHandler:performHTTPRequest({
            url = url,
            download_timeout = not is_image,
            sink = function(chunk)
                if chunk then
                    size = size + #chunk
                    assert(size <= 16 * 1024 * 1024, _("HTML or image exceeds 16 MiB"))
                    chunks[#chunks + 1] = chunk
                end
                return 1
            end,
        })
        if not result.success and not is_image then fetch_failure = result end
        assert(result.success, result.error or _("HTML download failed"))
        return table.concat(chunks)
    end
    local ok, err = pcall(function()
        if allow_replace == false then
            local lfs = require("libs/libkoreader-lfs")
            assert(
                not (lfs.symlinkattributes or lfs.attributes)(filepath, "mode"),
                _("The destination is already occupied.")
            )
        end
        return require("ao3lib.library.html_epub").convert(
            fetch(source.html_link),
            partial,
            source.id,
            fetch,
            source.html_link,
            HTTPQueryHandler.progress
        )
    end)
    if not ok then
        os.remove(partial)
        if type(err) ~= "string" and require("ao3lib.ao3.background").isCancelled(err) then error(err, 0) end
        local failure = fetch_failure or {}
        failure.success = false
        failure.error = T(_("HTML fallback failed: %1"), tostring(err))
        return failure
    end
    local missing_images = tonumber(err) or 0
    if staging then return { success = true, staged = partial, missing_images = missing_images } end
    local allowed, reason = true
    if allow_replace == false then
        local lfs = require("libs/libkoreader-lfs")
        allowed = not (lfs.symlinkattributes or lfs.attributes)(filepath, "mode")
        reason = _("The destination became occupied during download.")
    end
    if allowed and before_commit then
        local checked, value, why = pcall(before_commit)
        allowed = checked and value
        reason = checked and why or tostring(value)
    end
    if not allowed then
        os.remove(partial)
        return { success = false, error = reason or _("The work changed during download.") }
    end
    local renamed, why = os.rename(partial, filepath)
    if not renamed then
        os.remove(partial)
        return { success = false, error = T(_("Could not save EPUB: %1"), tostring(why)) }
    end
    return { success = true, filepath = filepath, missing_images = missing_images }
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

    local response_result, root = Http.getHTML(HTTPQueryHandler, url)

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
    local status = requireLogin(self:getSessionStatus(), _("Please sign in to manage favorite tags."))
    if not status.success then return status end
    local result, root = Http.getHTML(HTTPQueryHandler, getAO3URL() .. path)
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

    local headers = HTTPQueryHandler:getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers.Accept = "application/json, text/javascript, */*; q=0.01"
    headers["X-Requested-With"] = "XMLHttpRequest"
    headers["X-CSRF-Token"] = token.token
    local result, body = Http.postForm(HTTPQueryHandler, getAO3URL() .. state.action, data, { headers = headers })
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
        local result, root =
            Http.getHTML(HTTPQueryHandler, getAO3URL() .. "/users/" .. username .. "/muted/users?page=" .. page)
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

function AO3LibClient:getMutedUsers(silent)
    return mutedUsers(self:getSessionStatus(), silent)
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
    local list = self:getMutedUsers()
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
    local response, root = Http.getHTML(HTTPQueryHandler, getAO3URL() .. confirm)
    if not response.success then return response end
    local action = require("ao3lib.ao3.muted_users").confirm(root, base, not want_muted)
    if not action then return { success = false, error = _("AO3 did not provide the expected mute confirmation.") } end
    local token = self:requestAO3Token()
    if not token.success then return token end
    local fields = { authenticity_token = token.token }
    if not want_muted then fields._method = "delete" end

    local headers = HTTPQueryHandler:getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    response = Http.postForm(HTTPQueryHandler, getAO3URL() .. action, fields, { headers = headers })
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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, html_root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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
    local result, root =
        Http.getHTML(HTTPQueryHandler, getAO3URL() .. "/collections/" .. collection_id .. "/bookmarks?page=" .. page_no)
    if not result.success then return { success = false, error = result.error } end
    return { success = true, works = BookmarkParser.parseUserBookmarks(root) }
end

function AO3LibClient:getCollectionInfo(collection_id)
    if not tostring(collection_id or ""):match("^[%w_%-]+$") then
        return { success = false, error = _("Invalid collection ID.") }
    end
    local response, root = Http.getHTML(HTTPQueryHandler, getAO3URL() .. "/collections/" .. collection_id)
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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch account history. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local works = nil

    works = WorkParser.parseAccountHistory(root)

    return {
        success = true,
        works = works,
    }
end

function AO3LibClient:getUserSeries(username, pseud, page_no)
    page_no = page_no or 1
    logger.dbg(
        "AO3Lib.koplugin: Fetching series for user: " .. tostring(username) .. ", page no: " .. tostring(page_no)
    )
    local url = T("%1/users/%2/pseuds/%3/series?page=%4", getAO3URL(), username, pseud, page_no)

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, root = Http.getHTML(HTTPQueryHandler, url)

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

    local request_result, html_root = Http.getHTML(HTTPQueryHandler, url)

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

    local headers = HTTPQueryHandler:getDefaultHeaders()
    headers["Accept"] = "application/json, text/javascript, */*; q=0.01"
    headers["X-Requested-With"] = "XMLHttpRequest"
    headers["Accept-Encoding"] = nil

    local request_result, results = Http.get(HTTPQueryHandler, url, { headers = headers })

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

    local request_result = Http.postForm(HTTPQueryHandler, kudos_url, {
        ["authenticity_token"] = authenticity_token,
        ["kudo[commentable_id]"] = tostring(work_id),
        ["kudo[commentable_type]"] = "Work",
    })

    if request_result.success and request_result.status == 201 then return {
        success = true,
    } end

    if request_result.status == 422 then
        return {
            success = false,
            error = _("You have already left kudos here. :)"),
        }
    end

    return {
        success = false,
        error = request_result.error
            or T(_("Failed to kudos work. Status: %1"), request_result.status or _("unknown error")),
    }
end

function AO3LibClient:getHiddenTags(work_id, kind)
    if not tostring(work_id):match("^%d+$") or (kind ~= "warnings" and kind ~= "freeforms") then
        return { success = false, error = _("Invalid tag request.") }
    end

    local headers = HTTPQueryHandler:getDefaultHeaders()
    headers.Accept = "text/javascript"
    -- Rails protects JavaScript GET responses from non-XHR requests too.
    headers["X-Requested-With"] = "XMLHttpRequest"
    local url = getAO3URL() .. "/tags/show_hidden.js?creation_type=Work&creation_id=" .. work_id .. "&tag_type=" .. kind
    local result, body = Http.get(HTTPQueryHandler, url, { headers = headers })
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
        HTTPQueryHandler,
        getAO3URL() .. path .. "?show_comments=true&page=" .. page,
        { cookies = { view_adult = "true" } }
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
    local status = requireLogin(self:getSessionStatus(), _("Please sign in to comment."))
    if not status.success then return status end

    -- Using the dedicated new form makes accepted posts redirect to /comments/ID,
    -- including moderated posts. A redirect to login is never treated as success.
    local form_url = getAO3URL() .. path .. "/new"
    local fetched, root = Http.getHTML(HTTPQueryHandler, form_url, { cookies = { view_adult = "true" } })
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
    local headers = HTTPQueryHandler:getDefaultHeaders()

    headers.Referer = form_url
    local posted = Http.postForm(
        HTTPQueryHandler,
        getAO3URL() .. path,
        data,
        { headers = headers, cookies = { view_adult = "true" } }
    )
    local location = posted.response_headers and posted.response_headers.location
    local absolute = location and require("socket.url").absolute(getAO3URL(), location)
    local id = absolute and absolute:match("^" .. getAO3URL():gsub("(%W)", "%%%1") .. "/comments/(%d+)$")
    if posted.success and (posted.status == 302 or posted.status == 303) and id then
        return { success = true, comment_id = id }
    end
    if not posted.success then
        return {
            success = false,
            submission_uncertain = true,
            error = T(
                _("%1 Check comments before trying again; it may already have been posted."),
                posted.error or _("Could not confirm the comment.")
            ),
        }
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
    local kudos_url = T("%1/works/%2/%3", getAO3URL(), work_id, later_or_read and "mark_as_read" or "mark_for_later")

    local request_result = Http.postForm(HTTPQueryHandler, kudos_url, {
        ["authenticity_token"] = authenticity_token,
        ["_method"] = "patch",
    })

    if request_result.success and request_result.status == 302 then return {
        success = true,
    } end

    return {
        success = false,
        error = request_result.error
            or T(_("Failed to mark work. Status: %1"), request_result.status or _("unknown error")),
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

    local headers = HTTPQueryHandler:getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers["Accept"] = "application/json, text/javascript, */*; q=0.01"
    headers["X-Requested-With"] = "XMLHttpRequest"
    headers["X-CSRF-Token"] = authenticity_token

    local result, response_text = Http.postForm(HTTPQueryHandler, url, form, { headers = headers })

    if result.success and result.status == 201 then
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
    if subscription_id and result.success and result.status == 200 then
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
        error = result.error or T(_("Failed to update subscription. Status: %1"), result.status or _("unknown error")),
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
    local status = requireLogin(self:getSessionStatus(), _("Please sign in to manage subscriptions."))
    if not status.success then return status end
    local result, root = Http.getHTML(HTTPQueryHandler, getAO3URL() .. path)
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
    local result, root = Http.getHTML(HTTPQueryHandler, url)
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
        HTTPQueryHandler,
        getAO3URL() .. "/" .. (kind == "work" and "works" or "series") .. "/" .. id .. "/bookmarks?page=" .. page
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

    local result, root = Http.getHTML(HTTPQueryHandler, url)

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
    local result, root = Http.getHTML(HTTPQueryHandler, bookmark_form_url)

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
    local status = requireLogin(self:getSessionStatus(), _("Please sign in to manage bookmarks."))
    if not status.success then return status end
    local result, root = Http.getHTML(HTTPQueryHandler, getAO3URL() .. "/series/" .. series_id)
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

    local headers = HTTPQueryHandler:getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers["X-CSRF-Token"] = authenticity_token

    local result, body_content = Http.postForm(HTTPQueryHandler, url, form_data, { headers = headers })

    if result.success and (result.status == 302 or result.status == 200) then
        local error_message = BookmarkParser.formError(body_content)
        if error_message then
            return {
                success = false,
                error = T(_("Failed to update bookmark. Error message: %1"), error_message),
            }
        end

        return {
            success = true,
            bookmark_id = result.response_headers
                and result.response_headers["location"]
                and result.response_headers["location"]:match("/bookmarks/(%d+)"),
        }
    end

    return {
        success = false,
        error = result.error or T(_("Failed to update bookmark. Status: %1"), result.status or _("unknown error")),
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

    local headers = HTTPQueryHandler:getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers["X-CSRF-Token"] = authenticity_token

    local result = Http.postForm(HTTPQueryHandler, url, form_data, { headers = headers })

    if result.success and result.status == 302 then return {
        success = true,
    } end

    return {
        success = false,
        error = result.error or T(_("Failed to update bookmark. Status: %1"), result.status or _("unknown error")),
    }
end

-- HTTPQueryHandler
HTTPQueryHandler.cookies = {}

local CookieJar = require("ao3lib.ao3.cookies")

function HTTPQueryHandler:saveCookiesToConfig()
    if self.in_worker then
        self.cookies_dirty = true
        return
    end
    Config:saveSetting("cookies", self.cookies)
end

function HTTPQueryHandler:loadCookiesFromConfig()
    if self.in_worker then return end
    local savedCookies = Config:readSetting("cookies")
    if savedCookies then self.cookies = savedCookies end
end

function HTTPQueryHandler:getCookies(custom_cookies, url)
    self:loadCookiesFromConfig()
    local cookieHeader = {}
    local request_domain = url:match("^(https?://[^/]+)")
    local cookies_for_this_domain = self.cookies[request_domain] or {}

    for __, cookie in pairs(cookies_for_this_domain) do
        if CookieJar.matches(cookie, url) then table.insert(cookieHeader, T("%1=%2", cookie.name, cookie.value)) end
    end

    if custom_cookies then
        for key, value in pairs(custom_cookies) do
            table.insert(cookieHeader, T("%1=%2", key, value))
        end
    end

    return table.concat(cookieHeader, "; ")
end

function HTTPQueryHandler:setCookies(response_headers, request_url)
    local request_domain = request_url:match("^(https?://[^/]+)")
    if response_headers["set-cookie"] then
        local set_cookie_value = response_headers["set-cookie"]
        local parsed_cookies = CookieJar.parse(set_cookie_value, request_url)

        for _, current_cookie in ipairs(parsed_cookies) do
            if not self.cookies[request_domain] then self.cookies[request_domain] = {} end
            if CookieJar.expired(current_cookie) then
                self.cookies[request_domain][current_cookie.name] = nil
            else
                self.cookies[request_domain][current_cookie.name] = current_cookie
            end
        end

        self:saveCookiesToConfig()
    end
end

function HTTPQueryHandler.getDefaultHeaders()
    return {
        ["User-Agent"] = "Mozilla/5.0 (platform; rv:gecko-version) Gecko/gecko-trail Firefox/firefox-version",
        ["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        ["Accept-Language"] = "en-US,en;q=0.5",
        ["Sec-GPC"] = 1,
        ["Connection"] = "keep-alive",
        ["DNT"] = "1", -- Do Not Track
    }
end

function HTTPQueryHandler:performHTTPRequest(request, retries)
    return Http.request(request, self, retries)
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
        if name == "startLoggedInSession" or name == "endLoggedInSession" then notifyAccountCaches("invalidate") end
        local Background = require("ao3lib.ao3.background")
        if not HTTPQueryHandler.in_worker and Background.available() then
            assert(coroutine.running(), "AO3 request requires a network continuation")
            local args = { n = select("#", ...), ... }
            local staged, reservation
            if name == "downloadEpub" then
                local err
                reservation, err = require("ao3lib.core.tempfile").reserve(args[3] .. ".ao3-")
                if not reservation then
                    return { success = false, error = T(_("Could not create EPUB download: %1"), tostring(err)) }
                end
                staged = reservation .. ".part"
            end
            local cookies = Config:readSetting("cookies", {})
            local packet, err = Background.await(function(progress)
                HTTPQueryHandler.in_worker = true
                HTTPQueryHandler.cookies = cookies
                if staged then HTTPQueryHandler.progress = progress end
                local result
                if staged then
                    result = operation(args[1], args[2], args[3], args[4], nil, staged)
                else
                    result = operation(unpack(args, 1, args.n))
                end
                return { result = result, cookies = HTTPQueryHandler.cookies_dirty and HTTPQueryHandler.cookies or nil }
            end, {
                progress = staged ~= nil,
                text = (name:match("^get") or name:match("^search") or staged)
                        and _("Loading from AO3…\n\nTap or press Back to cancel.")
                    or _(
                        "Contacting AO3…\n\nTap or press Back to stop waiting. An account action may already have completed; check before trying again."
                    ),
                cleanup = staged and function()
                    os.remove(staged)
                    os.remove(reservation)
                end or nil,
            })
            if not packet then
                return { success = false, unexpected_response = true, error = err or _("AO3 request failed.") }
            end
            if packet.cookies and not Background.isDetached() then
                HTTPQueryHandler.cookies = packet.cookies
                Config:saveSetting("cookies", packet.cookies)
            end
            local result = packet.result
            if staged and result and result.success then
                local allowed, reason = true
                if args[4] == false then
                    local lfs = require("libs/libkoreader-lfs")
                    allowed = not (lfs.symlinkattributes or lfs.attributes)(args[3], "mode")
                    reason = _("The destination became occupied during download.")
                end
                if allowed and args[5] then
                    local checked, ok, why = pcall(args[5])
                    allowed = checked and ok
                    reason = checked and why or tostring(ok)
                end
                if not allowed then
                    os.remove(staged)
                    return { success = false, error = reason or _("The work changed during download.") }
                end
                local renamed, why = os.rename(staged, args[3])
                if not renamed then
                    return { success = false, error = T(_("Could not save EPUB: %1"), tostring(why)) }
                end
                result.filepath = args[3]
                result.staged = nil
            end
            if type(result) ~= "table" then
                return { success = false, error = _("AO3 returned an unexpected response.") }
            end
            local payload = payloads[name]
            if result.success and payload and type(result[payload]) ~= "table" then
                return { success = false, unexpected_response = true, error = _("AO3 returned incomplete data.") }
            end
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
        if not result.success and type(result.error) ~= "string" then
            result.error = _("AO3 request failed. Please try again later.")
        end
        return observeSessionResult(name, result)
    end
end

-- Keep the original entry point bound to the wrapped operation.
AO3LibClient.GetSessionStatus = AO3LibClient.getSessionStatus

return AO3LibClient
