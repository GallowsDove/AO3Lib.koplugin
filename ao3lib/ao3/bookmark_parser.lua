local Parser = require("ao3lib.ao3.parser")
local WorkParser = require("ao3lib.ao3.work_parser")
local M = {}

function M.parseUserBookmarks(root, account)
    Parser.validate(root, "#main")
    local bookmarks = { total = Parser.parseWorkCount(root) }
    local elements = root:select("li.bookmark")

    local count = 1

    for _, element in ipairs(elements) do
        local user = element:select("div.user.module")[1]
        local bookmark = {}
        local personal_id
        if user then
            local byline = user:select("h5.byline a")[1]
            -- The byline may display a pseud. Match the account in its URL.
            local href = byline and byline.attributes and byline.attributes.href or ""
            local owner = href:match("^/users/([^/]+)/pseuds/") or href:match("^/users/([^/]+)/?$")
            if account and owner == account then
                personal_id = (element.attributes.id or ""):match("^bookmark_(%d+)$")
            end
            local date = user:select("p.datetime")[1]
            local notes = user:select("blockquote.notes")[1]
            bookmark.bookmarker = byline and Parser.parseFromHTML(byline:getcontent()) or nil
            bookmark.date = date and Parser.parseFromHTML(date:getcontent()) or nil
            bookmark.notes = notes and Parser.parseFromHTML(notes:getcontent()) or nil
            bookmark.tags = {}
            for _, tag in ipairs(user:select("ul.tags a.tag")) do
                local name = Parser.parseFromHTML(tag:getcontent())
                if name ~= "" then bookmark.tags[#bookmark.tags + 1] = name end
            end
            bookmark.collections = {}
            for _, link in ipairs(user:select("ul.meta a")) do
                local href = link.attributes and link.attributes.href or ""
                if href:match("^/collections/") then
                    local name = Parser.parseFromHTML(link:getcontent())
                    if name ~= "" then bookmark.collections[#bookmark.collections + 1] = name end
                end
            end
        end
        local status = element:select("p.status span.private")[1] and "private"
            or element:select("p.status span.rec")[1] and "rec"
            or element:select("p.status span.hidden")[1] and "hidden"
            or element:select("p.status span.public")[1] and "public"
        bookmark.status = status
        -- Check if bookmark is for deleted fic, if so, set title accordingly
        local deletedElement = element:select(".message")[1]
        if deletedElement and deletedElement:getcontent():find("This has been deleted, sorry!") then
            local work = {}
            work.title = "Deleted Work"
            work.id = nil
            work.is_deleted = true
            work.bookmark = bookmark
            table.insert(bookmarks, count, work)
            count = count + 1
        else
            local work = WorkParser.parseWorkElement(element)
            if work then
                work.bookmark = bookmark
                if work.id then work.bookmarkID = personal_id end
            end
            table.insert(bookmarks, count, work or { is_unavailable = true })
            count = count + 1
        end
    end

    return bookmarks
end

local function commaSeparated(form, selector)
    local input = form:select(selector)[1]
    local value = input and input.attributes and input.attributes.value or ""
    local items = {}
    for item in value:gmatch("[^,]+") do
        item = item:match("^%s*(.-)%s*$")
        if item ~= "" then items[#items + 1] = item end
    end
    return table.concat(items, ", ")
end

local function checked(form, selector)
    local input = form:select(selector)[1]
    return input and input.attributes and input.attributes.checked == "checked" or false
end

local function parseForm(form)
    if not form then return { notes = "", tags = "", collections = "", private = false, rec = false } end
    local notes = form:select("textarea#bookmark_notes")[1]
    return {
        notes = notes and Parser.parseFromHTML(notes:getcontent()) or "",
        tags = commaSeparated(form, "input#bookmark_tag_string"),
        collections = commaSeparated(form, "input#bookmark_collection_names"),
        private = checked(form, "input#bookmark_private"),
        rec = checked(form, "input#bookmark_rec"),
    }
end

function M.credentials(root, action)
    local form = root:select("#bookmark-form > form")[1]
    if not form or (form.attributes.action or ""):gsub("/$", "") ~= action then return end
    local token, pseud
    for _, input in ipairs(form:select("input")) do
        local attrs = input.attributes
        if attrs.name == "authenticity_token" then token = attrs.value end
        if attrs.name == "bookmark[pseud_id]" then pseud = attrs.value end
    end
    for _, select in ipairs(form:select("select")) do
        if select.attributes.name == "bookmark[pseud_id]" then
            for _, option in ipairs(select:select("option")) do
                if option.attributes.selected ~= nil then pseud = option.attributes.value end
            end
        end
    end
    return token, pseud and pseud:match("^%d+$")
end

function M.parseUsersWorkBookmark(root)
    return parseForm(root:select("#bookmark-form > form")[1])
end

function M.formLink(root, work_id)
    local button = root:select("a.bookmark_form_trigger_for_" .. work_id)[1]
    local href = button and button.attributes and button.attributes.href
    if href then return href, href:match("/bookmarks/(%d+)/edit") end
end

function M.parseSeriesBookmark(root, series_id)
    local form = root:select("#bookmark-form > form")[1]
    local action = form and form.attributes and form.attributes.action or ""
    local bookmark_id = action:match("^/bookmarks/(%d+)/?$")
    local create_path = "/series/" .. series_id .. "/bookmarks"
    if not bookmark_id and action ~= create_path and action ~= create_path .. "/" then return nil end
    return parseForm(form), bookmark_id
end

function M.formError(root)
    local errors = root:select("#error")
    if #errors == 0 then errors = root:select("div.error") end
    if errors[1] then return Parser.unescapeText(errors[1]:getcontent():gsub("<[^>]+>", "")) end
end

return M
