local Parser = require("ao3lib.ao3.parser")
local _ = require("gettext")
local T = require("ffi/util").template
local M = {}

local function sessionUsername(root)
    for _, link in ipairs(root:select('a[href^="/users/"]')) do
        local href = link.attributes and link.attributes.href
        local username = href and href:match("^/users/([^/]+)$")
        if username then return username end
    end
end

function M.parseIdentity(html)
    local Listing = require("ao3lib.ao3.listing_html")
    local navigation, reason = Listing.extract(html, "identity")
    if not navigation then return nil, reason end
    local username = sessionUsername(Listing.parse(navigation))
    if not username then return nil, "missing_profile_link" end
    return username
end

function M.parseSession(root)
    if not root:select("#main")[1] then
        return { success = false, error = _("AO3 returned an unexpected session page. Please try again later.") }
    end
    local is_logged_in = #root:select("body.logged-in") > 0

    if is_logged_in then
        local username = sessionUsername(root)
        if not username then
            return {
                session_exists = true,
                success = false,
                error = _("Failed to parse username from AO3 homepage."),
            }
        end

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

local function profileCount(root, selector, label)
    -- The header may link to the same page without a count (My Bookmarks).
    for _, link in ipairs(root:select(selector)) do
        local text = Parser.parseFromHTML(link:getcontent()):gsub(",", "")
        local count = text:match(label .. "%s*%((%d+)%)")
        if count then return tonumber(count) end
    end
end

function M.parseUserPage(root)
    local username_element = root:select("div.primary > h2.heading")[1]
    if not username_element then error("Unexpected AO3 page layout") end
    local user_fandoms = root:select("div #user-fandoms > ol > li")

    local fandom_list = {}

    for _, fandom in pairs(user_fandoms) do
        local link = fandom:select("a")[1]
        local name = Parser.unescapeText(link:getcontent())
        local count = fandom:getcontent():gsub("<a[^>]*>.-</a>", ""):gsub(",", ""):match("%((%d+)%)")
        local fandom_id = link.attributes.href:match("fandom_id=(%d+)")
        if name then
            table.insert(fandom_list, { name = name, count = count and tonumber(count) or 0, id = fandom_id })
        end
    end

    local author_full = Parser.unescapeText(username_element:getcontent())
    author_full = author_full and author_full:gsub("%s+", "") or "Unknown User"

    local username, pseud
    if string.find(author_full, "%(") and string.find(author_full, "%)") then
        username = string.match(author_full, "%((.-)%)")
        pseud = string.match(author_full, "^(.-)%s*%(")
    else
        username = author_full
        pseud = author_full
    end

    return {
        username = username,
        pseud = pseud,
        fandoms = fandom_list,
        subscriptionID = require("ao3lib.ao3.subscriptions").status(root, "User"),
        total_pseuds = profileCount(root, T("a[href$='%1/pseuds']", username), "All Pseuds") or 1,
        total_works = profileCount(root, T("[href$='%1/works']", pseud), "Works") or 0,
        total_series = profileCount(root, T("[href$='%1/series']", pseud), "Series") or 0,
        total_bookmarks = profileCount(root, T("[href$='%1/bookmarks']", pseud), "Bookmarks") or 0,
        total_collections = profileCount(root, T("[href$='%1/collections']", username), "Collections") or 0,
        total_gifts = profileCount(root, T("[href$='%1/gifts']", username), "Gifts") or 0,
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
