local Parser = require("ao3lib.ao3.parser")
local logger = require("ao3lib.core.logger")
local M = {}

function M.parseSeriesDetails(root, id)
    local heading = root:select("h2.heading")[1]
    local meta = root:select("dl.series.meta")[1]
    local info = { id = id, title = heading and Parser.parseFromHTML(heading:getcontent()) or nil }
    info.subscriptionID = require("ao3lib.ao3.subscriptions").status(root, "Series", id)
    if not meta then return info end
    local labels = meta:select("dt")
    local values = meta:select("dd")
    for index, label in ipairs(labels) do
        local name = Parser.parseFromHTML(label:getcontent()):gsub("%s*:%s*$", ""):lower()
        local value = values[index]
        if value then
            local text = Parser.parseFromHTML(value:getcontent())
            if name == "creator" or name == "creators" then
                info.author = text
                info.authors = {}
                for _, link in ipairs(value:select("a")) do
                    local author = Parser.linkedAuthor(link)
                    if author then info.authors[#info.authors + 1] = author end
                end
            elseif name == "series begun" then
                info.begun = text
            elseif name == "series updated" then
                info.updated = text
            elseif name == "description" then
                info.summary = text
            elseif name == "notes" then
                info.notes = text
            end
        end
    end
    local words = meta:select("dd.words")[1]
    local count = meta:select("dd.works")[1]
    info.words = words and Parser.parseFromHTML(words:getcontent()) or nil
    info.work_count = count and Parser.parseFromHTML(count:getcontent()) or nil
    -- Completion has no class in AO3's series stats; read the nested pairs.
    local stats = meta:select("dl.stats")[1]
    if stats then
        -- AO3 omits the bookmarks row when there are no public bookmarks.
        info.bookmarks = "0"
        local ds, vs = stats:select("dt"), stats:select("dd")
        for index, label in ipairs(ds) do
            local name = Parser.parseFromHTML(label:getcontent()):gsub("%s*:%s*$", ""):lower()
            if name == "complete" and vs[index] then
                info.complete = Parser.parseFromHTML(vs[index]:getcontent())
            elseif name == "bookmarks" and vs[index] then
                info.bookmarks = Parser.parseFromHTML(vs[index]:getcontent())
            end
        end
    end
    return info
end

function M.parseUserSeriesPage(root)
    Parser.validate(root, "#main")
    local series_list = {}
    local elements = root:select("li.series")

    for _, element in ipairs(elements) do
        local titleElement = element:select(".heading > a")[1]
        local href = titleElement and titleElement.attributes and titleElement.attributes.href
        local path = type(href) == "string" and href:gsub("^https?://[^/]+", ""):gsub("[?#].*$", "")
        local id = path and tonumber(path:match("^/series/(%d+)/?$"))
        if id then
            local title = Parser.parseFromHTML(titleElement:getcontent())

            local authorElement = element:select(".heading > a[rel='author']")[1]
            local author = authorElement and Parser.unescapeText(authorElement:getcontent()) or nil
            local author_href = authorElement and authorElement.attributes and authorElement.attributes.href or ""
            local author_username, author_pseud = author_href:match("^/users/([%w_%-]+)/pseuds/([%w_%-]+)")

            local dateElement = element:select(".datetime")[1]

            local date_posted = dateElement and Parser.unescapeText(dateElement:getcontent()) or ""

            local fandomElements = element:select(".fandoms > a")
            local fandoms = {}
            for _, fandomElement in pairs(fandomElements) do
                local content = fandomElement:getcontent()
                if content then table.insert(fandoms, Parser.unescapeText(content)) end
            end

            local warnings = Parser.parseArchiveWarnings(element, element:select(".warnings > strong > a"))

            local relationshipsElements = element:select(".relationships > a")
            local relationships = {}
            for _, relationshipElement in pairs(relationshipsElements) do
                local content = relationshipElement:getcontent()
                if content then table.insert(relationships, Parser.unescapeText(content)) end
            end

            local charactersElements = element:select(".characters > a")
            local characters = {}

            for _, characterElement in pairs(charactersElements) do
                local content = characterElement:getcontent()
                if content then table.insert(characters, Parser.unescapeText(content)) end
            end

            local otherTagsElements = element:select(".freeforms > a")
            local other_tags = {}

            for _, otherTagElement in pairs(otherTagsElements) do
                local content = otherTagElement:getcontent()
                if content then table.insert(other_tags, Parser.unescapeText(content)) end
            end

            local summaryElement = element:select(".summary")[1]
            local summary = summaryElement and Parser.parseFromHTML(summaryElement:getcontent())

            local wordCountElement = element:select("dd.words")[1]
            logger.dbg(
                wordCountElement and wordCountElement:getcontent():gsub(",", "") or "No word count element found"
            )
            local word_count = wordCountElement and tonumber(wordCountElement:getcontent():gsub(",", ""), 10) or 0

            local workCountElement = element:select("dd.works")[1]
            local work_count = workCountElement and tonumber(workCountElement:getcontent():gsub(",", ""), 10) or 0

            local bookmark_countElement = element:select("dd.bookmarks")[1]
            local bookmark_count = bookmark_countElement
                    and tonumber(bookmark_countElement:getcontent():gsub(",", ""), 10)
                or 0

            local series = {
                id = id,
                title = title,
                author = author,
                author_username = author_username,
                author_pseud = author_pseud,
                date_posted = date_posted,
                fandoms = fandoms,
                warnings = warnings,
                relationships = relationships,
                characters = characters,
                tags = other_tags,
                summary = summary,
                word_count = word_count,
                work_count = work_count,
                bookmark_count = bookmark_count,
            }

            series_list[#series_list + 1] = series
        end
    end

    return series_list
end

return M
