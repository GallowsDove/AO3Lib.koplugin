local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template
local WorkParser = require("ao3lib.ao3.work_parser")
local CollectionParser = require("ao3lib.ao3.collection_parser")
local BookmarkParser = require("ao3lib.ao3.bookmark_parser")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")
local Shared = require("ao3lib.ao3.client.shared")

local M = {}

function M:getWorksFromCollection(collection_id, page_no)
    logger.dbg(
        "AO3Lib.koplugin: Fetching works from collection ID: "
            .. tostring(collection_id)
            .. ", page no: "
            .. tostring(page_no)
    )
    page_no = page_no or 1
    local url = T("%1/collections/%2/works?page=%3", Shared.getAO3URL(), collection_id, page_no)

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

function M:getBookmarksFromCollection(collection_id, page_no)
    if not tostring(collection_id or ""):match("^[%w_%-]+$") then
        return { success = false, error = _("Invalid collection ID.") }
    end
    page_no = tonumber(page_no) or 1
    if page_no < 1 or page_no % 1 ~= 0 then return { success = false, error = _("Invalid page.") } end
    local result, root, account = Http.getHTML(
        Session,
        Shared.getAO3URL() .. "/collections/" .. collection_id .. "/bookmarks?page=" .. page_no,
        { listing = "bookmarks", identity = true }
    )
    if not result.success then return { success = false, error = result.error } end
    return { success = true, works = BookmarkParser.parseUserBookmarks(root, account) }
end

function M:getCollectionInfo(collection_id)
    if not tostring(collection_id or ""):match("^[%w_%-]+$") then
        return { success = false, error = _("Invalid collection ID.") }
    end
    local response, root =
        Http.getHTML(Session, Shared.getAO3URL() .. "/collections/" .. collection_id, { listing = "collection" })
    if not response.success then return { success = false, error = response.error } end

    local info = CollectionParser.parseCollection(root, collection_id)
    if not info then return { success = false, error = _("AO3 returned an unexpected collection page.") } end
    return { success = true, collection = info }
end

function M:searchForCollections(search_query)
    logger.dbg("AO3Lib.koplugin: Executing collection search for query: " .. tostring(search_query))
    if not search_query or search_query == "" then
        return {
            success = false,
            error = _("Collection search query cannot be empty"),
        }
    end

    local encoded_query = Shared.urlEncode(search_query)

    local url = string.format("%s/autocomplete/collection_title?term=%s", Shared.getAO3URL(), encoded_query)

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

return M
