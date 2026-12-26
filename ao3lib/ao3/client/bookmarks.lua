local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template
local Parser = require("ao3lib.ao3.parser")
local BookmarkParser = require("ao3lib.ao3.bookmark_parser")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")
local Shared = require("ao3lib.ao3.client.shared")

local M = {}

local function getBookmarkEntries(kind, id, page)
    if not tostring(id or ""):match("^%d+$") then
        return { success = false, error = kind == "work" and _("Invalid work ID.") or _("Invalid series ID.") }
    end
    page = tonumber(page) or 1
    if page < 1 or page % 1 ~= 0 then return { success = false, error = _("Invalid page.") } end
    local result, root = Http.getHTML(
        Session,
        Shared.getAO3URL() .. "/" .. (kind == "work" and "works" or "series") .. "/" .. id .. "/bookmarks?page=" .. page,
        { listing = "bookmark_entries" }
    )
    if not result.success then return { success = false, error = result.error } end
    local parsed = require("ao3lib.ao3.bookmark_entries").parse(root, Parser.parseFromHTML, page)
    return parsed or { success = false, error = _("AO3 returned an unexpected bookmark page.") }
end
function M:getWorkBookmarks(id, page)
    return getBookmarkEntries("work", id, page)
end
function M:getSeriesBookmarks(id, page)
    return getBookmarkEntries("series", id, page)
end

function M:getUsersWorkBookmark(work_id)
    logger.dbg("AO3Lib.koplugin: Fetching bookmark for work. Work ID: " .. tostring(work_id))

    local login_status = Shared.checkedLogin(self, _("User must be logged in to fetch bookmarks."))
    if not login_status.success then return login_status end

    local url = T("%1/works/%2/bookmarks", Shared.getAO3URL(), work_id)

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

    local bookmark_form_url = Shared.getAO3URL() .. href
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

function M:getUsersSeriesBookmark(series_id)
    if not tostring(series_id or ""):match("^%d+$") then return { success = false, error = _("Invalid series ID.") } end
    local status = Shared.requireLogin(self:getSessionStatus(true), _("Please sign in to manage bookmarks."))
    if not status.success then return status end
    local result, root = Http.getHTML(Session, Shared.getAO3URL() .. "/series/" .. series_id)
    if not result.success then return { success = false, error = result.error } end

    local bookmark_data, bookmark_id = BookmarkParser.parseSeriesBookmark(root, series_id)
    if not bookmark_data then
        return { success = false, error = _("AO3 did not return a valid series bookmark form.") }
    end
    return { success = true, bookmark_id = bookmark_id, bookmark_data = bookmark_data }
end

function M:updateBookmark(work_id, bookmark_id, notes, tags, collections, private, rec, kind)
    logger.dbg("AO3Lib.koplugin: Updating bookmark. Work ID: " .. tostring(work_id))

    local login_status, authenticity_token =
        Shared.authenticatedForm(self, _("User must be logged in to edit bookmarks."))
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
        url = T("%1/bookmarks/%2", Shared.getAO3URL(), bookmark_id)
        form_data["_method"] = "put"
        form_data["commit"] = "Update"
    else
        url = T("%1/%2/%3/bookmarks", Shared.getAO3URL(), kind == "series" and "series" or "works", work_id)
        form_data["commit"] = "Create"

        local pseud_result = self:getAccountPseudID(login_status.username)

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

    local result, __, root = Shared.postAccountForm(url, form_data, { headers = headers })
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

function M:deleteBookmark(bookmark_id)
    logger.dbg("AO3Lib.koplugin: Deleting bookmark. Bookmark ID: " .. tostring(bookmark_id))

    local login_status, authenticity_token =
        Shared.authenticatedForm(self, _("User must be logged in to delete bookmarks."))
    if not login_status.success then return login_status end

    local url = T("%1/bookmarks/%2", Shared.getAO3URL(), bookmark_id)
    local form_data = {
        ["authenticity_token"] = authenticity_token,
        ["_method"] = "delete",
    }

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers["X-CSRF-Token"] = authenticity_token

    local result = Shared.postAccountForm(url, form_data, { headers = headers })
    if not result.success then return result end
    if result.status == 302 then return { success = true } end

    return {
        success = false,
        error = T(_("Failed to update bookmark. Status: %1"), result.status or _("unknown error")),
    }
end

return M
