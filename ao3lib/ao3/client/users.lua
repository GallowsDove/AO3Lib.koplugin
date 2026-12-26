local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template
local Parser = require("ao3lib.ao3.parser")
local WorkParser = require("ao3lib.ao3.work_parser")
local SeriesParser = require("ao3lib.ao3.series_parser")
local UserParser = require("ao3lib.ao3.user_parser")
local CollectionParser = require("ao3lib.ao3.collection_parser")
local BookmarkParser = require("ao3lib.ao3.bookmark_parser")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")
local Shared = require("ao3lib.ao3.client.shared")

local M = {}

local function pageQuery(parameters)
    local parts = {}
    for key, value in pairs(parameters) do
        if value then table.insert(parts, string.format("%s=%s", key, value)) end
    end
    return table.concat(parts, "&")
end

function M:getWorksFromUserPage(username, pseud, category, fandom_id, page_no)
    local url
    if category == "gifts" then
        url = T("%1/users/%2/gifts", Shared.getAO3URL(), username)
    else
        url = T("%1/users/%2/pseuds/%3/%4", Shared.getAO3URL(), username, pseud, category)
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

    local bookmarks = category == "bookmarks"
    local request_result, root, account = Http.getHTML(Session, url, {
        listing = bookmarks and "bookmarks" or "works",
        identity = bookmarks,
    })

    if not request_result.success then
        return {
            success = false,
            error = request_result.error
                or T(_("Failed to fetch user works. Status: %1"), request_result.status or _("unknown error")),
        }
    end

    local works = nil

    if bookmarks then
        works = BookmarkParser.parseUserBookmarks(root, account)
    else
        works = WorkParser.parseWorkSearchResults(root)
    end

    return {
        success = true,
        works = works,
    }
end

function M:getWorksFromAccountHistory(marked_for_later, page_no)
    local login_status = Shared.requireLogin(
        self:getSessionStatus(),
        marked_for_later and _("User is not logged in. Please log in to access marked for later list.")
            or _("User is not logged in. Please log in to access account history.")
    )
    if not login_status.success then return login_status end

    local username = login_status.username

    local url

    url = T("%1/users/%2/readings", Shared.getAO3URL(), username)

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
    return { success = true, works = WorkParser.parseAccountHistory(root, marked_for_later) }
end

function M:getUserSeries(username, pseud, page_no)
    page_no = page_no or 1
    logger.dbg(
        "AO3Lib.koplugin: Fetching series for user: " .. tostring(username) .. ", page no: " .. tostring(page_no)
    )
    local url = T("%1/users/%2/pseuds/%3/series?page=%4", Shared.getAO3URL(), username, pseud, page_no)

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

function M:getUserCollections(username, page_no)
    page_no = page_no or 1
    logger.dbg(
        "AO3Lib.koplugin: Fetching collections for user: " .. tostring(username) .. ", page no: " .. tostring(page_no)
    )
    local url = T("%1/users/%2/collections?page=%3", Shared.getAO3URL(), username, page_no)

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

function M:getUserData(username, pseud)
    local url = T("%1/users/%2/pseuds/%3", Shared.getAO3URL(), username, pseud)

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

function M:getUserPseuds(username)
    local url = T("%1/users/%2/pseuds", Shared.getAO3URL(), username)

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

function M:searchForUsers(search_query, page_no)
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

    local encoded_query = Shared.urlEncode(search_query)

    local url = string.format(
        "%s/people/search?people_search%%5Bquery%%5D=%s&page=%d",
        Shared.getAO3URL(),
        encoded_query,
        page_no
    )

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

return M
