local util = require("util")
local htmlparser = require("htmlparser")
htmlparser_looplimit = 1000000000
local M = {}

function M.parseHTML(body)
    return htmlparser.parse(body)
end

function M.validate(root, selector)
    if not root or not root:select(selector)[1] then error("Unexpected AO3 page layout") end
end

function M.isLoggedOut(root)
    return root:select("body.logged-out")[1] ~= nil
end

function M.requiresLogin(root)
    -- Header login forms also appear on public pages.
    if not M.isLoggedOut(root) then return false end
    for _, form in ipairs(root:select("#main form")) do
        if form.attributes and form.attributes.action == "/users/login" then return true end
    end
    return false
end

function M.unescapeText(str)
    local unescape_map = {
        ["lt"] = "<",
        ["gt"] = ">",
        ["amp"] = "&",
        ["quot"] = '"',
        ["apos"] = "'",
    }

    local gsub = string.gsub
    local result = gsub(str, "(&(#?)([%d%a]+);)", function(orig, n, s)
        if unescape_map[s] then
            return unescape_map[s]
        elseif n == "#" then -- unescape unicode
            local codepoint
            -- Determine if the code point is written as a decimal or hexadecimal number
            if string.sub(s, 1, 1) == "x" then
                codepoint = tonumber(string.sub(s, 2), 16)
            else
                codepoint = tonumber(s)
            end
            return util.unicodeCodepointToUtf8(codepoint)
        else
            return orig
        end
    end)
    return result
end

function M.parseFromHTML(str)
    return M.unescapeText(
        str
            :gsub("<br%s*/?>", "\n") -- Replace <br> tags with new lines
            :gsub("</p>", "\n\n") -- Add double new lines for paragraph breaks
            :gsub("<[^>]+>", "") -- Remove other HTML tags
            :gsub("^%s*(.-)%s*$", "%1") -- Trim whitespace
    )
end

function M.linkedAuthor(link)
    local href = (link.attributes or {}).href or ""
    local username, pseud = href:match("/users/([%w_%-]+)/pseuds/([%w_%-]+)")
    username = username or href:match("^/users/([%w_%-]+)/?$")
    if username then
        return { name = M.parseFromHTML(link:getcontent()), username = username, pseud = pseud or username }
    end
end

function M.listingPagination(root, page_no, label)
    local total_items
    for _, selector in ipairs({ "#main > h2", "#main > h3" }) do
        for _, heading in ipairs(root:select(selector)) do
            local text = M.parseFromHTML(heading:getcontent())
            local count = text:match("of%s+([%d,]+)%s+" .. label) or text:match("([%d,]+)%s+" .. label)
            if count then
                total_items = tonumber((count:gsub(",", "")))
                break
            end
        end
        if total_items then break end
    end

    local total_pages, next_page = page_no, nil
    for _, selector in ipairs({ "ol.pagination a", "div.pagination a" }) do
        for _, link in ipairs(root:select(selector)) do
            local n = tonumber(((link.attributes or {}).href or ""):match("[?&]page=(%d+)"))
            if n and n > total_pages then total_pages = n end
        end
    end
    for _, selector in ipairs({ "ol.pagination li.next a", "div.pagination a.next", 'a[rel="next"]' }) do
        for _, link in ipairs(root:select(selector)) do
            local n = tonumber(((link.attributes or {}).href or ""):match("[?&]page=(%d+)"))
            if n and n > page_no then
                next_page = n
                break
            end
        end
        if next_page then break end
    end
    if not next_page and total_pages > page_no then next_page = page_no + 1 end
    if next_page and total_pages <= page_no then total_pages = nil end

    return total_items, total_pages, next_page
end

-- Counts are shared by searches, bookmarks and history. Keep an unknown
-- count unknown rather than treating the loaded batch as the whole library.
function M.parseWorkCount(root)
    for _, selector in ipairs({ "#main > h3", "#main > h2" }) do
        for _, heading in ipairs(root:select(selector)) do
            local text = M.parseFromHTML(heading:getcontent())
            local count = text:match("([%d,]+)%s+Found")
                or text:match("of%s+([%d,]+)%s+[Ww]orks?%f[%A]")
                or text:match("of%s+([%d,]+)%s+[Bb]ookmarks?%f[%A]")
                or text:match("([%d,]+)%s+[Ww]orks?%f[%A]")
                or text:match("([%d,]+)%s+[Bb]ookmarks?%f[%A]")
                or text:match("History%s*%(([%d,]+)%)")
            if count then return tonumber((count:gsub(",", ""))) end
        end
    end
end

-- Logged-in preferences can replace warning tags with a reveal control.
-- Respect that control before considering any symbol tooltip fallback.
function M.parseTagLinks(links)
    local values, hidden = {}, false
    for _, link in ipairs(links) do
        if require("ao3lib.ao3.hidden_tags").isReveal(link) then
            hidden = true
        else
            local value = M.parseFromHTML(link:getcontent())
            if value ~= "" then values[#values + 1] = value end
        end
    end
    if hidden then return {}, true end
    return values, false
end

function M.parseArchiveWarnings(root, links)
    local _, hidden = M.parseTagLinks(links)
    if hidden then return {}, true end
    local out, seen = {}, {}
    local function add(value)
        value = M.parseFromHTML(value):gsub("%s+", " "):match("^%s*(.-)%s*$")
        if value ~= "" and not seen[value] then
            out[#out + 1] = value
            seen[value] = true
        end
    end
    for _, link in ipairs(links) do
        local href = link.attributes and link.attributes.href or ""
        local label = M.parseFromHTML(link:getcontent())
        if not href:find("/tags/show_hidden", 1, true) and label ~= "Show warnings" then add(label) end
    end
    if #out == 0 then
        for _, symbol in ipairs(root:select(".required-tags .warnings")) do
            local title = symbol.attributes and symbol.attributes.title
            if title and title ~= "" then
                for warning in title:gmatch("[^,]+") do
                    add(warning)
                end
            end
        end
    end
    return out, false
end

function M.parseTagSearchResults(root)
    M.validate(root, "#main")
    local fandom_elements = root:select("li > span > a.tag") -- Adjust the selector based on AO3's HTML structure
    --
    local fandoms = {}
    for _, element in ipairs(fandom_elements) do
        -- Extract the fandom name
        local fandom_name = element:getcontent()

        -- Extract the number of uses from the parent `<span>` element
        local parent_span = element.parent
        if parent_span then
            -- Remove the fandom name from the parent span content
            local parent_content = parent_span:getcontent()
            -- Extract the last set of parentheses
            local uses_text = parent_content:match(".*%((%d+)%)$") -- Match the last number in parentheses

            if fandom_name and uses_text then
                table.insert(fandoms, {
                    name = M.unescapeText(fandom_name),
                    uses = tonumber(uses_text),
                })
            end
        end
    end

    return fandoms
end

return M
