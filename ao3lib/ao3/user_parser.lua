local Parser = require("ao3lib.ao3.parser")
local logger = require("ao3lib.core.logger")
local _ = require("gettext")
local T = require("ffi/util").template
local M = {}

function M.parseSession(root)
    if not root:select("#main")[1] then
        return { success = false, error = _("AO3 returned an unexpected session page. Please try again later.") }
    end
    local is_logged_in = #root:select("body.logged-in") > 0

    if is_logged_in then
        local usernames_select = root:select('a[href^="/users/"]')

        -- Filter out any links that do not match the expected "/users/username" pattern
        for index = #usernames_select, 1, -1 do
            local href = usernames_select[index].attributes and usernames_select[index].attributes.href
            if not href or not href:match("^/users/[^/]+$") then table.remove(usernames_select, index) end
        end

        if #usernames_select == 0 then
            return {
                session_exists = true,
                success = false,
                error = _("Failed to parse username from AO3 homepage."),
            }
        end

        -- parse username from "/users/username" href
        local username = usernames_select[1].attributes.href:match("/users/([^/]+)")

        return {
            session_exists = true,
            logged_in = true,
            username = username,
            success = true,
        },
            root
    elseif Parser.isLoggedOut(root) then
        return {
            session_exists = true,
            logged_in = false,
            username = nil,
            success = true,
        }
    end
    return {
        success = false,
        unexpected_response = true,
        error = _("AO3 returned an unexpected session page. Please try again later."),
    }
end

function M.parseUserPage(root)
    Parser.validate(root, "div.primary > h2.heading")
    -- Implementation for parsing user page goes here
    local user_fandoms = root:select("div #user-fandoms > ol > li")

    local fandom_list = {}

    for _, fandom in pairs(user_fandoms) do
        local name = Parser.unescapeText(fandom:select("a")[1]:getcontent())
        local count = fandom:getcontent():gsub("<a[^>]*>.-</a>", ""):match("%((%d+)%)")
        local fandom_id = fandom:select("a")[1].attributes.href:match("fandom_id=(%d+)")
        if name then
            table.insert(fandom_list, { name = name, count = count and tonumber(count) or 0, id = fandom_id })
        end
    end

    local username_element = root:select("div.primary > h2.heading")[1]
    local author_full = username_element and Parser.unescapeText(username_element:getcontent())
    author_full = author_full and author_full:gsub("%s+", "") or "Unknown User"

    local username, pseud
    if string.find(author_full, "%(") and string.find(author_full, "%)") then
        username = string.match(author_full, "%((.-)%)")
        pseud = string.match(author_full, "^(.-)%s*%(")
    else
        username = author_full
        pseud = author_full
    end

    local total_pseuds_search = T("a[href$='%1/pseuds']", username)
    local total_pseuds_element = root:select(total_pseuds_search)[1]

    local total_pseuds = nil
    if total_pseuds_element then
        local total_pseuds_text = total_pseuds_element:getcontent()
        total_pseuds = total_pseuds_text:match("All Pseuds%s*%((%d+)%)")

        total_pseuds = tonumber(total_pseuds)
    end

    local total_works_search = T("[href$='%1/works']", pseud)
    local total_works_element = root:select(total_works_search)[1]

    local total_works = nil
    if total_works_element then
        local total_works_text = total_works_element:getcontent()
        total_works = total_works_text:match("Works%s*%((%d+)%)")

        total_works = tonumber(total_works)
    end

    local total_series_search = T("[href$='%1/series']", pseud)
    local total_series_element = root:select(total_series_search)[1]

    local total_series = nil

    if total_series_element then
        local total_series_text = total_series_element:getcontent()
        total_series = total_series_text:match("Series%s*%((%d+)%)")
        logger.dbg(
            "AO3Lib.koplugin: Found total series text: "
                .. tostring(total_series_text)
                .. ", extracted total series: "
                .. tostring(total_series)
        )

        total_series = tonumber(total_series)
    end

    local total_bookmarks_search = T("[href$='%1/bookmarks']", pseud)
    local total_bookmarks_element = root:select(total_bookmarks_search)[1]
    local total_bookmarks = nil

    if total_bookmarks_element then
        local total_bookmarks_text = total_bookmarks_element:getcontent()
        total_bookmarks = total_bookmarks_text:match("Bookmarks%s*%((%d+)%)")

        -- Handle skipping the "My Bookmarks" element that appears in the header if the user is logged in
        if not total_bookmarks then
            total_bookmarks_element = root:select(total_bookmarks_search)[2]
            total_bookmarks_text = total_bookmarks_element and total_bookmarks_element:getcontent() or ""
            total_bookmarks = total_bookmarks_text:match("Bookmarks%s*%((%d+)%)")
        end

        total_bookmarks = tonumber(total_bookmarks)
    end

    local total_collections_search = T("[href$='%1/collections']", username)
    local total_collections_element = root:select(total_collections_search)[1]
    local total_collections = nil

    if total_collections_element then
        local total_collections_text = total_collections_element:getcontent()
        total_collections = total_collections_text:match("Collections%s*%((%d+)%)")

        total_collections = tonumber(total_collections)
    end

    local total_gifts_search = T("[href$='%1/gifts']", username)
    local total_gifts_element = root:select(total_gifts_search)[1]
    local total_gifts = nil

    if total_gifts_element then
        local total_gifts_text = total_gifts_element:getcontent()
        total_gifts = total_gifts_text:match("Gifts%s*%((%d+)%)")

        total_gifts = tonumber(total_gifts)
    end

    return {
        username = username,
        pseud = pseud,
        fandoms = fandom_list,
        total_pseuds = total_pseuds or 1,
        total_works = total_works or 0,
        total_series = total_series or 0,
        total_bookmarks = total_bookmarks or 0,
        total_collections = total_collections or 0,
        total_gifts = total_gifts or 0,
    }
end

function M.parseUserPseuds(root)
    Parser.validate(root, "#main")
    local pseuds = {}
    local elements = root:select("li.pseud")

    local count = 1

    for _, element in ipairs(elements) do
        local pseudElement = element:select("h4.heading > a")[1]
        if pseudElement then
            local pseud_name = Parser.unescapeText(pseudElement:getcontent())

            local worksElement = element:select("h5.heading > a[href$='/works']")[1]
            local recsElement = element:select("h5.heading > a[href$='recs_only=true']")[1]

            local work_count = nil
            local rec_count = nil

            if worksElement then
                local works_text = worksElement:getcontent()
                work_count = tonumber(works_text:match("([%d,]+) work"):gsub(",", ""), 10)
            end

            if recsElement then
                local recs_text = recsElement:getcontent()
                rec_count = tonumber(recs_text:match("([%d,]+) rec"):gsub(",", ""), 10)
            end

            local pseud = {
                name = pseud_name,
                works_count = work_count or 0,
                recs_count = rec_count or 0,
            }

            table.insert(pseuds, count, pseud)
            count = count + 1
        end
    end

    return pseuds
end

function M.parseAccountPseudID(root)
    Parser.validate(root, "#main")
    local element = root:select(".edit_pseud")[1]

    local pseud_id = element and element.attributes and element.attributes.id:match("edit_pseud_(%d+)") or false

    return pseud_id
end

function M.parseUserSearchResults(root)
    Parser.validate(root, "#main")
    local users = {}
    local elements = root:select("li.user")

    local count = 1

    for _, element in ipairs(elements) do
        local usernameElements = element:select("h4.heading > a")
        if usernameElements then
            local username = nil
            local pseud = nil
            local work_count = nil
            local bookmark_count = nil

            if usernameElements[2] == nil then
                username = Parser.unescapeText(usernameElements[1]:getcontent())
                pseud = username
            else
                username = Parser.unescapeText(usernameElements[2]:getcontent())
                pseud = usernameElements[1]:getcontent()
            end

            local worksElement = element:select("h5.heading > a[href$='/works']")[1]
            local bookmarksElement = element:select("h5.heading > a[href$='/bookmarks']")[1]

            if worksElement then
                local works_text = worksElement:getcontent()
                work_count = tonumber(works_text:match("([%d,]+) works"):gsub(",", ""), 10)
            end

            if bookmarksElement then
                local bookmarks_text = bookmarksElement:getcontent()
                bookmark_count = tonumber(bookmarks_text:match("([%d,]+) bookmarks"):gsub(",", ""), 10)
            end

            local user = {
                username = username,
                pseud = pseud,
                works_count = work_count or 0,
                bookmarks_count = bookmark_count or 0,
            }

            table.insert(users, count, user)
            count = count + 1
        end
    end

    return users
end

return M
