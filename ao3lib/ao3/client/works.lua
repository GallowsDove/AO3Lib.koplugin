local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template
local Parser = require("ao3lib.ao3.parser")
local WorkParser = require("ao3lib.ao3.work_parser")
local SeriesParser = require("ao3lib.ao3.series_parser")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")
local Shared = require("ao3lib.ao3.client.shared")

local M = {}

function M:getWorkMetadata(work_id)
    logger.dbg("AO3Lib.koplugin: Fetching metadata for work ID: " .. tostring(work_id))
    local url = T("%1/works/%2", Shared.getAO3URL(), work_id)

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
    -- Some work pages link to the bookmark editor without embedding the form.
    if work_metadata.bookmarkID == nil and tostring(work_id):match("^%d+$") then
        local href, id = require("ao3lib.ao3.bookmark_parser").formLink(html_root, work_id)
        if id then
            work_metadata.bookmarkID = id
        elseif href == "/works/" .. work_id .. "/bookmarks/new" then
            work_metadata.bookmarkID = false
        end
    end

    return {
        success = true,
        work_metadata = work_metadata,
    }
end

function M:downloadEpub(source, filepath, allow_replace, before_commit, staging)
    return require("ao3lib.ao3.download").epub(source, filepath, allow_replace, before_commit, staging)
end

function M:searchByParameters(parameters, page_no)
    local page = page_no or 1 -- Default to the first page if no page is specified
    logger.dbg("AO3Lib.koplugin: Executing work search by parameters. Page no: " .. tostring(page_no))
    local query = {}

    -- Build the query string from the parameters
    for key, value in pairs(parameters) do
        if value == "" then
            table.insert(query, string.format("%s=", Shared.urlEncode(key))) -- Include empty parameters
        elseif type(value) == "table" then
            -- Handle nested parameters (e.g., include_work_search[character_ids][])
            for _, subValue in ipairs(value) do
                table.insert(query, string.format("%s=%s", Shared.urlEncode(key), Shared.urlEncode(subValue))) -- Encode [] as %5B%5D
            end
        else
            table.insert(query, string.format("%s=%s", Shared.urlEncode(key), Shared.urlEncode(value)))
        end
    end
    table.insert(query, "page=" .. page)
    local queryString = table.concat(query, "&")

    -- Construct the full URL
    local global_search = parameters.tag_id == nil or parameters.tag_id == ""
    local url = global_search and string.format("%s/works/search?commit=Search&%s", Shared.getAO3URL(), queryString)
        or string.format("%s/works?commit=Sort+and+Filter&%s", Shared.getAO3URL(), queryString)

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

function M:searchByTag(tag_name, sort_by, page_no)
    local page = page_no or 1
    logger.dbg(
        "AO3Lib.koplugin: Executing work search by tag: " .. tostring(tag_name) .. ", page no: " .. tostring(page_no)
    )
    local sort_column = sort_by or "revised_at"

    local path = Shared.tagPath(tag_name)
    if not path then return { success = false, error = _("Invalid tag name.") } end
    local url = Shared.getAO3URL() .. path .. T("?page=%1&work_search[sort_column]=%2", page, sort_column)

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

function M:searchForTags(search_query, tag_type)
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

    local encoded_query = Shared.urlEncode(search_query)

    local url = string.format(
        "%s/tags/search?tag_search%%5Bname%%5D=%s&tag_search%%5Bfandoms%%5D=&tag_search%%5Btype%%5D=%s&tag_search%%5Bwrangling_status%%5D=canonical&tag_search%%5Bsort_column%%5D=uses&tag_search%%5Bsort_direction%%5D=desc&commit=Search+Tags",
        Shared.getAO3URL(),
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

function M:getWorksFromSeries(series_id, page_no)
    logger.dbg(
        "AO3Lib.koplugin: Fetching works from series ID: " .. tostring(series_id) .. ", page no: " .. tostring(page_no)
    )
    page_no = page_no or 1
    local url = T("%1/series/%2?page=%3", Shared.getAO3URL(), series_id, page_no)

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

function M:kudosWork(work_id)
    logger.dbg("AO3Lib.koplugin: Sending kudos to work. Work ID: " .. tostring(work_id))
    local login_status, authenticity_token = Shared.authenticatedForm(
        self,
        _("User must be logged in to kudos works."),
        { allow_cached = true, token_error = _("Failed to retrieve AO3 token for kudos: %1") }
    )
    if not login_status.success then return login_status end

    local kudos_url = T("%1/kudos.js", Shared.getAO3URL())

    local request_result = Shared.postAccountForm(kudos_url, {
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

function M:getHiddenTags(work_id, kind)
    if not tostring(work_id):match("^%d+$") or (kind ~= "warnings" and kind ~= "freeforms") then
        return { success = false, error = _("Invalid tag request.") }
    end

    local headers = Session.getDefaultHeaders()
    headers.Accept = "text/javascript"
    -- Rails protects JavaScript GET responses from non-XHR requests too.
    headers["X-Requested-With"] = "XMLHttpRequest"
    local url = Shared.getAO3URL()
        .. "/tags/show_hidden.js?creation_type=Work&creation_id="
        .. work_id
        .. "&tag_type="
        .. kind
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

function M:getComments(work_id, chapter_id, page_no, thread_id)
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
        Shared.getAO3URL() .. path .. "?show_comments=true&page=" .. page,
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

function M:commentOnWork(content, work_id, chapter_id, parent_id)
    local Comments = require("ao3lib.ao3.comments")
    local path = Comments.path(work_id, chapter_id, parent_id)
    if not path then return { success = false, error = _("Invalid comment target.") } end
    if type(content) ~= "string" or not content:find("%S") then
        return { success = false, error = _("Comment content cannot be empty.") }
    end
    if #content:gsub("[\128-\191]", "") > 10000 then
        return { success = false, error = _("Comment exceeds 10,000 characters.") }
    end
    -- Using the dedicated new form makes accepted posts redirect to /comments/ID,
    -- including moderated posts. A redirect to login is never treated as success.
    local form_url = Shared.getAO3URL() .. path .. "/new"
    local fetched, root, username = Http.getHTML(Session, form_url, {
        listing = "comment_form",
        cookies = { view_adult = "true" },
        require_login = true,
        identity = true,
    })
    if not fetched.success then return fetched end

    -- Only a signed-in identity in navigation can replace a live login check.
    if not username then
        local status = Shared.checkedLogin(self, _("Please sign in to comment."))
        if not status.success then return status end
    end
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
    local posted = Shared.postAccountForm(
        Shared.getAO3URL() .. path,
        data,
        { headers = headers, cookies = { view_adult = "true" } }
    )
    local location = posted.response_headers and posted.response_headers.location
    local absolute = location and require("socket.url").absolute(Shared.getAO3URL(), location)
    local id = absolute and absolute:match("^" .. Shared.getAO3URL():gsub("(%W)", "%%%1") .. "/comments/(%d+)$")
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

function M:markForLaterWork(work_id, later_or_read)
    logger.dbg("AO3Lib.koplugin: Marking work. Work ID: " .. tostring(work_id))
    local login_status, authenticity_token = Shared.authenticatedForm(
        self,
        _("User must be logged in to mark work."),
        { allow_cached = true, token_error = _("Failed to retrieve AO3 token for marking work: %1") }
    )
    if not login_status.success then return login_status end

    -- Mark As Read True, Mark For Later False
    local mark_url =
        T("%1/works/%2/%3", Shared.getAO3URL(), work_id, later_or_read and "mark_as_read" or "mark_for_later")

    local request_result = Shared.postAccountForm(mark_url, {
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

return M
