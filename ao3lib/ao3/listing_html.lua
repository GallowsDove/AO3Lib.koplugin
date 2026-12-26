-- Keep complete result subtrees so the normal DOM selectors still handle
-- metadata, hidden tags and unavailable works. Unknown layouts return nil.
local M = {}
local raw = { script = true, style = true, textarea = true }

local function hasClass(tag, name)
    local classes = tag:match('%sclass%s*=%s*"([^"]*)"') or tag:match("%sclass%s*=%s*'([^']*)'")
    return classes and (" " .. classes:gsub("%s+", " ") .. " "):find(" " .. name .. " ", 1, true)
end

local function id(tag)
    return tag:match([=[%sid%s*=%s*["']([^"']+)["']]=])
end

-- Profile counts may be outside #main. Keep the actual count links in
-- document order, independent of the dashboard's wrapper or position.
local count_paths = { works = true, series = true, bookmarks = true, pseuds = true, collections = true, gifts = true }
local function profileSection(tag, name)
    if name == "a" then
        local path = tag:match([=[%shref%s*=%s*["'][^"']*/(%w+)["']]=])
        if count_paths[path] then return "count" end
    elseif name == "form" and tag:find("/subscriptions", 1, true) then
        return "subscription"
    elseif id(tag) == "user-fandoms" then
        return "fandoms"
    elseif name == "div" and hasClass(tag, "primary") then
        return "primary"
    end
end

-- The pagination parser also accepts controls outside #main. Preserve
-- those layouts by passing the entire document to the normal parser.
local function externalPagination(html, main, last)
    if not html:find("pagination", 1, true) and not html:find("next", 1, true) then return false end
    for _, pattern in ipairs({ "<ol%s[^>]*pagination", "<div%s[^>]*pagination", [=[<a%s[^>]-rel%s*=%s*["']next["']]=] }) do
        local first = html:find(pattern)
        if first and (first < main or html:find(pattern, last + 1)) then return true end
    end
end

-- Sections that can be copied independently of surrounding navigation.
-- A collection dashboard can precede #main. Normal comment pages scope all
-- replies and pagination to the placeholder, even when it is empty.
local function detailSection(mode, tag, name)
    if mode == "profile" then return profileSection(tag, name) end
    if mode == "comments" then
        if id(tag) == "comments_placeholder" then return "comments" end
    elseif id(tag) == "dashboard" then
        return "dashboard"
    elseif name == "div" and hasClass(tag, "primary") and hasClass(tag, "header") and hasClass(tag, "module") then
        return "primary"
    end
end

-- Keep complete controls, including hidden fields, selects and notes.
-- A missing marker or an unbalanced subtree falls back to the full page.
local controls = {
    bookmark_link = { element = "a", marker = "bookmark_form_trigger_for_" },
    bookmark_form = { element = "div", marker = "bookmark-form" },
    favorite_form = { element = "form", marker = "/favorite_tags" },
    subscription_form = { element = "form", marker = "/subscriptions" },
    comment_form = { element = "form", marker = "comment_for_" },
    mute_form = { element = "form", marker = "/muted/users" },
    pseud_form = { element = "form", marker = "edit_pseud_" },
}

-- Collapse adjacent plain tag links into one group before DOM indexing.
-- Keep the original escaped labels. Newlines separate labels, so multiline
-- text, nested markup, reveal controls and warnings stay on the DOM path.
local plain_tags = { freeforms = true, characters = true, relationships = true }
local function tagRun(html, start)
    local quote, class = html:match([=[^<li class=(["'])(%a+)%1>]=], start)
    if not plain_tags[class] then return end
    local pattern = "^%s*<li class="
        .. quote
        .. class
        .. quote
        .. '>%s*<a class="tag" href="/tags/([^"<>]+)/works">([^<>\r\n]+)</a>%s*</li>'
    local labels, pos = {}, start
    while true do
        local _, last, path, label = html:find(pattern, pos)
        if not last or path:find("show_hidden", 1, true) then break end
        labels[#labels + 1] = label
        pos = last + 1
    end
    if #labels < 2 then return end
    return pos, '<li class="' .. class .. '" data-ao3lib-tags="1">' .. table.concat(labels, "\n") .. "</li>", #labels
end

-- The scanner already rejects '<' inside a tag. A '>' inside a quoted
-- value would truncate the tag, leaving an unmatched opening quote.
local function completeAttributes(tag)
    local pos = 1
    while true do
        local eq = tag:find("=", pos, true)
        if not eq then return true end
        local quote = tag:sub(eq + 1, eq + 1)
        if quote ~= '"' and quote ~= "'" then return false end
        local last = tag:find(quote, eq + 2, true)
        if not last then return false end
        pos = last + 1
    end
end

function M.extract(html, mode)
    local control = controls[mode]
    local fragments = control or mode == "profile" or mode == "collection" or mode == "comments"
    local metadata = mode == "work_metadata"
    if fragments and not html:find("<div", 1, true) then return nil, "missing_container" end
    local identity = mode == "identity"
    local account = identity or mode == "session" or mode == "mutes"
    local paginated = mode == "comment_thread"
        or mode == "bookmark_entries"
        or mode == "series_list"
        or mode == "collections"
        or mode == "subscriptions"
        or mode == "mutes"
    local whole_main = account
        or paginated
        or metadata
        or mode == "tag_search"
        or mode == "user_search"
        or mode == "pseuds"
    local item_class = mode == "bookmarks" and "bookmark" or "work"
    if account then
        if not html:find("logged-in", 1, true) or not html:find("<div", 1, true) then return nil, "unknown_session" end
    elseif not fragments and not whole_main and not html:find("<li", 1, true) then
        return nil, "no_items"
    end
    if whole_main and not html:find("<div", 1, true) then return nil, "missing_main" end
    local body, user_links = nil, {}
    local void = require("htmlparser.voidelements")
    local stack, parts = {}, { '<div id="main">' }
    local main, capture, depth, listing, found_item
    local compact = mode == "works" and not html:find("data-ao3lib-tags", 1, true)
    local tags_depth, list_resume
    local tag_count = 0
    local attributes_checked = true
    local section, primary, counts, comments, has_main
    local chapters, discard, resume, workskin, thread
    local pos = 1
    while true do
        local start = html:find("<", pos, true)
        if not start then
            if capture then return nil, "unclosed_section" end
            if not fragments then return nil, main and "unclosed_main" or "missing_main" end
            if control then
                if not has_main or #parts == 1 then return nil, "missing_account_control" end
            elseif mode == "comments" then
                if not has_main or not comments then return nil, "missing_comments" end
            elseif not primary then
                return nil, "missing_primary"
            elseif mode == "profile" and not counts then
                return nil, "missing_counts"
            end
            parts[#parts + 1] = "</div>"
            return table.concat(parts), nil, nil, attributes_checked
        end
        while tags_depth == #stack and html:sub(start, start + 3) == "<li " do
            local next_pos, group, count = tagRun(html, start)
            if not next_pos then break end
            parts[#parts + 1] = html:sub(list_resume or capture, start - 1)
            parts[#parts + 1] = group
            tag_count = tag_count + count
            list_resume = next_pos
            start = html:find("<", next_pos, true)
            if not start then return nil, "unclosed_section" end
        end
        local _, last, closing, name = html:find("^<(/?)([%w:_%-]+)[^<>]*>", start)
        if html:sub(start, start + 3) == "<!--" then
            local _, finish = html:find("-->", start + 4, true)
            if not finish then return nil, "unclosed_comment" end
            last = finish
        elseif not name then
            if main or capture then return nil, "unexpected_markup" end
            last = start
        elseif raw[name] then
            if capture then attributes_checked = false end
            local _, finish = html:find("</" .. name .. "%s*>", last + 1)
            if not finish then return nil, "unclosed_raw" end
            last = finish
        elseif fragments and not capture then
            -- Ignore markup outside the requested sections.
            if closing == "" and not void[name] then
                if control then
                    if name == "div" and id(html:sub(start, last)) == "main" then has_main = true end
                    section = name == control.element
                        and html:sub(start, last):find(control.marker, 1, true)
                        and "control"
                else
                    local tag = html:sub(start, last)
                    if id(tag) == "main" then has_main = true end
                    section = detailSection(mode, tag, name)
                end
                if section then
                    stack[1], capture, depth = name, start, 1
                end
            end
        elseif not fragments and not main then
            -- Session parsing uses the body class and the first direct user
            -- link. Preserve the original anchors in order and let the
            -- existing parser identify the account from their hrefs.
            if account and name == "body" and closing == "" then
                body = html:sub(start, last)
                if not hasClass(body, "logged-in") or hasClass(body, "logged-out") then
                    return nil, "unknown_session"
                end
            elseif (identity or mode == "session") and body and name == "a" and closing == "" then
                local anchor = html:sub(start, last)
                if anchor:find("/users/", 1, true) then user_links[#user_links + 1] = anchor .. "</a>" end
            elseif name == "div" and closing == "" and id(html:sub(start, last)) == "main" then
                if account and not body then return nil, "missing_body" end
                if (identity or mode == "session") and #user_links == 0 then return nil, "missing_user_links" end
                -- A rotation check needs only the account navigation. Never
                -- consider author or profile links in the page content.
                if identity then return body .. table.concat(user_links) .. "</body>" end
                main = start
                if metadata then
                    parts, resume = {}, start
                end
                stack[1] = name
            end
        elseif closing == "/" then
            if tags_depth == #stack then tags_depth = nil end
            if stack[#stack] ~= name then return nil, "mismatched_tag" end
            if metadata then
                if #stack == chapters then chapters = nil end
                if #stack == discard then
                    discard, resume = nil, last + 1
                end
            end
            if main and #stack == 1 then
                if metadata then
                    if not workskin then return nil, "missing_workskin" end
                    parts[#parts + 1] = html:sub(resume, last)
                    local reduced = table.concat(parts)
                    -- A moved form must not look like a missing bookmark or
                    -- subscription. Fall back if a control was trimmed away.
                    for _, marker in ipairs({ "bookmark-form", "edit_subscription_", "chapter_index" }) do
                        if html:find(marker, 1, true) and not reduced:find(marker, 1, true) then
                            return nil, "external_work_controls"
                        end
                    end
                    return reduced
                end
                if mode == "comment_thread" and not thread then return nil, "missing_thread" end
                if paginated and externalPagination(html, main, last) then return nil, "external_pagination" end
                -- Keep all forms, list entries and pagination within #main,
                -- including empty mute lists and unavailable series.
                if account then return body .. table.concat(user_links) .. html:sub(main, last) .. "</body>" end
                if whole_main then return html:sub(main, last) end
                if not found_item then return nil, "missing_" .. item_class .. "_list" end
                -- Series details can include nested lists and arbitrary notes.
                if mode == "series" then return html:sub(main, last) end
                parts[#parts + 1] = "</div>"
                return table.concat(parts), nil, tag_count, attributes_checked
            end
            if #stack == depth then
                local fragment = html:sub(list_resume or capture, last)
                list_resume = nil
                if section ~= "count" or fragment:gsub("<[^>]+>", ""):find("%([%d,]+%)") then
                    parts[#parts + 1] = fragment
                    if section == "primary" then primary = true end
                    if section == "count" then counts = true end
                    if section == "comments" then comments = true end
                end
                capture, depth = nil, nil
            end
            stack[#stack] = nil
        elseif not void[name] and html:byte(last - 1) ~= 47 then
            -- AO3's works index omits </p> before the results heading.
            -- HTML closes that paragraph implicitly when the heading starts.
            if mode == "works" and #stack == 2 and stack[2] == "p" and name == "h3" then stack[2] = nil end
            local keep = #stack == 1 and (name == "h2" or name == "h3")
            if metadata and not discard and name == "div" then
                -- Keep chapter prefaces and the chapter selector. Only omit
                -- story bodies, never summaries or bookmark forms.
                local tag = html:sub(start, last)
                local key = id(tag)
                if key == "workskin" then workskin = true end
                if key == "chapters" then chapters = #stack + 1 end
                local article = chapters
                    and hasClass(tag, "userstuff")
                    and (#stack == chapters or tag:match([=[%srole%s*=%s*["']article["']]=]))
                if article or key == "comments_placeholder" then
                    parts[#parts + 1] = html:sub(resume, start - 1)
                    discard = #stack + 1
                end
            elseif mode == "comment_thread" and name == "ol" and hasClass(html:sub(start, last), "thread") then
                thread = true
            end
            if fragments or whole_main then
                keep = false
            elseif name == "ol" or name == "ul" then
                local tag = html:sub(start, last)
                if hasClass(tag, item_class) and hasClass(tag, "index") then
                    if listing or capture then return nil, "multiple_lists" end
                    listing, keep = start, true
                elseif compact and listing and capture == listing and name == "ul" and hasClass(tag, "tags") then
                    tags_depth = #stack + 1
                elseif name == "ol" and hasClass(tag, "pagination") then
                    keep = true
                end
            elseif name == "li" and hasClass(html:sub(start, last), item_class) then
                if not listing or capture ~= listing then return nil, item_class .. "_outside_list" end
                found_item = true
            end
            stack[#stack + 1] = name
            if keep and not capture then
                capture, depth = start, #stack
            end
        end
        if attributes_checked and capture and closing == "" then
            attributes_checked = completeAttributes(html:sub(start, last))
        end
        pos = last + 1
    end
end

-- KOReader normally escapes angle brackets in attribute values by walking
-- every byte of every tag. Only bypass that pass for checked fragments.
function M.parse(input, attributes_checked)
    local parser = require("htmlparser")
    if
        rawget(_G, "htmlparser_opts") ~= nil
        or (attributes_checked ~= true and (input:find('=%s*"[^"]*[<>]') or input:find("=%s*'[^']*[<>]")))
    then
        return parser.parse(input), false
    end
    -- The parser reads this option synchronously. Restore it even on errors.
    rawset(_G, "htmlparser_opts", { keep_danger_placeholders = true })
    local ok, root = pcall(parser.parse, input)
    rawset(_G, "htmlparser_opts", nil)
    if not ok then error(root, 0) end
    return root, true
end

return M
