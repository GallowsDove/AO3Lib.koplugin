local Parser = require("ao3lib.ao3.parser")
local M = {}

function M.parseUserCollectionsPage(root)
    Parser.validate(root, "#main")
    local collection_list = {}
    local elements = root:select("li.collection")

    local count = 1

    for _, element in ipairs(elements) do
        local titleElement = element:select(".heading > a:not([class])")[1]
        if titleElement then
            --works
            --bookmarked items
            --prompts
            --challenges/subcollections

            local href = titleElement.attributes.href
            local id = href:match("/collections/([%w_-]+)")
            local title = Parser.parseFromHTML(titleElement:getcontent())

            local authorElements = element:select(".heading > a.owner")
            local author_table, authors = {}, {}
            for _, author in ipairs(authorElements) do
                table.insert(author_table, Parser.unescapeText(author:getcontent()))
                local account = Parser.linkedAuthor(author)
                if account then authors[#authors + 1] = account end
            end
            authorElements = element:select(".heading > a.mod")
            for _, author in ipairs(authorElements) do
                table.insert(author_table, Parser.unescapeText(author:getcontent()))
                local account = Parser.linkedAuthor(author)
                if account then authors[#authors + 1] = account end
            end
            local author = #author_table > 0 and table.concat(author_table, ", ") or nil

            local dateElement = element:select(".datetime")[1]

            local date_posted = dateElement and Parser.unescapeText(dateElement:getcontent()) or ""

            local tagElements = element:select(".tags > a.tag")
            local tags = {}

            for _, tagElement in pairs(tagElements) do
                local content = tagElement:getcontent()
                if content then table.insert(tags, Parser.unescapeText(content)) end
            end

            local typeElement = element:select("p.type")[1]
            local type = typeElement and Parser.parseFromHTML(typeElement:getcontent()):gsub("^%s*(.-)%s*$", "%1")
                or nil

            local summaryElement = element:select(".summary")[1]
            local summary = summaryElement
                    and Parser.unescapeText(
                        summaryElement
                            :getcontent()
                            :gsub("<br%s*/?>", "\n") -- Replace <br> tags with new lines
                            :gsub("</p>", "\n\n") -- Add double new lines for paragraph breaks
                            :gsub("<[^>]+>", "") -- Remove other HTML tags
                            :gsub("^%s*(.-)%s*$", "%1") -- Trim whitespace) or ""
                    )
                or ""

            local workCountElement = element:select("dd.works > a")[1]
            local work_count = workCountElement and tonumber(workCountElement:getcontent():gsub(",", ""), 10) or 0
            local bookmarkCountElement = element:select("dd.bookmarks > a")[1]
            local bookmark_count = bookmarkCountElement
                    and tonumber((Parser.parseFromHTML(bookmarkCountElement:getcontent()):gsub(",", "")))
                or nil
            local subcollectionsElement = element:select("dd.collections > a")[1]
            local promptElement = element:select("dd.prompts > a")[1]

            local collection = {
                id = id,
                title = title,
                author = author,
                authors = authors,
                type = type,
                date_posted = date_posted,
                tags = tags,
                summary = summary,
                work_count = work_count,
                bookmark_count = bookmark_count,
                subcollection_count = subcollectionsElement
                        and tonumber((Parser.parseFromHTML(subcollectionsElement:getcontent()):gsub(",", "")))
                    or nil,
                prompt_count = promptElement and tonumber(
                    (Parser.parseFromHTML(promptElement:getcontent()):gsub(",", ""))
                ) or nil,
            }

            table.insert(collection_list, count, collection)
            count = count + 1
        end
    end

    return collection_list
end

function M.parseCollection(root, collection_id)
    local header = root:select("div.primary.header.module")[1]
    local heading = header and header:select("h2.heading")[1]
    if not heading then return nil end
    local info = { id = collection_id, title = Parser.parseFromHTML(heading:getcontent()) }
    local description = header:select("blockquote.userstuff")[1]
    if description then
        info.summary =
            Parser.parseFromHTML(description:getcontent():gsub("<[bB][rR]%s*/?>", "\n"):gsub("</[pP]%s*>", "\n\n"))
    end
    local status = header:select("p.type")[1]
    if status then info.type = Parser.parseFromHTML(status:getcontent()) end
    for _, link in ipairs(root:select("#dashboard a")) do
        local href = (link.attributes or {}).href or ""
        local name = href:match("^/collections/[^/]+/(works)[/?#]?")
            or href:match("^/collections/[^/]+/(bookmarks)[/?#]?")
        if name then
            local text = Parser.parseFromHTML(link:getcontent())
            local count = text:match("%(([%d,]+)%)")
            if count then
                info[name == "works" and "work_count" or "bookmark_count"] = tonumber((count:gsub(",", "")))
            end
        end
    end
    return info
end

return M
