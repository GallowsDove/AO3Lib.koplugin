local escape = require("ao3lib.core.html").escape
local M = {}
local Bindings = require("ao3lib.ui.bindings")

function M.tagBindings(plugin, name, menu)
    if not menu then return end
    return Bindings.pair("tag", function()
        require("ao3lib.ui.tag_actions").browse(plugin, name)
    end, menu)
end

function M.text(value)
    if type(value) == "table" then return table.concat(value, ", ") end
    return tostring(value or "")
end

function M.paragraphs(value)
    local html = escape(M.text(value)):gsub("\r\n", "\n"):gsub("\n\n+", "</p><p>"):gsub("\n", "<br/>")
    return "<p>" .. html .. "</p>"
end

function M.actionLinks(wrapLabel)
    local actions, holds = {}, {}
    local function link(label, callback, hold)
        local text = escape(label)
        if not callback then return text end
        local id = #actions + 1
        actions[id], holds[id] = callback, hold
        if wrapLabel then text = '<span style="color:#000000">' .. text .. "</span>" end
        return '<a href="ao3-action:' .. id .. '" style="color:#000000;text-decoration:none">' .. text .. "</a>"
    end
    return link, actions, holds
end

-- Conservative HTML/CSS supported by KOReader's MuPDF renderer: tables for
-- alignment, relative sizes for device scaling, no browser-only layout rules.
M.css = [[
@page { margin: 0; }
body { margin: 0; line-height: 1.22; color: #000; background-color: #fff; }
a, a:link, a:visited, a:active { color: #000; text-decoration: none; }
p { margin: .25em 0; }
h1 { font-size: 1.25em; font-weight: bold; line-height: 1.1; margin: 0 0 .12em; }
h1, h1 a, h1 a:link, h1 a:visited, h1 a:active { color: #000; }
.tag-group .tag-heading { font-size: .72em; font-weight: bold; color: #000; }
table.heading { width: 100%; border-spacing: 0; margin: 0 0 .3em; }
table.heading td { vertical-align: top; padding: 0; }
table.heading td.square { width: 4em; padding-right: .5em; }
table.heading td.heading-text { text-align: left; }
table.badges { border-spacing: .1em; width: 3.6em; }
table.badges td { width: 1.7em; height: 1.7em; }
table.badges img { width: 1.7em; height: 1.7em; }
.author { font-size: .95em; font-style: normal; margin: 0; }
.fandom { font-size: .82em; color: #111; margin: .2em 0 0; }
.series { font-size: .9em; font-style: normal; margin: .25em 0; }
.work-facts { font-size: .85em; margin: .35em 0 .2em; }
.advisory { font-size: .74em; color: #111; margin: .2em 0; }
.status { font-weight: bold; color: #000; }
.summary { margin: .55em 0; }
.summary p { margin: .4em 0; }
.tag-group { margin: .3em 0; }
.tag-group p { font-size: .85em; line-height: 1.4; }
.chip { background-color: #fff; padding: .03em .15em; }
.relationships .chip { font-style: normal; }
.bookmark-info { border-top: 1px solid #777; margin-top: .8em; padding-top: .35em; color: #000; }
.bookmark-heading { font-size: .85em; font-weight: bold; margin: 0 0 .1em; }
.bookmark-meta { font-size: .78em; margin: .15em 0; }
.bookmark-tags { font-size: .85em; line-height: 1.4; margin: .2em 0; }
.bookmark-tags .tag-heading { font-size: .85em; font-weight: bold; }
.bookmark-notes { margin: .35em 0 0; font-size: .9em; }
.bookmark-notes p { margin: .25em 0; }
.footnote { border-top: 1px solid #777; margin-top: 1.1em; padding-top: .4em; font-size: .72em; color: #111; }
.footnote b { color: #000; }
.date { font-style: normal; }
.hidden-work h1 { margin-bottom: .4em; }
.hidden-work .hidden-label { font-size: .85em; font-weight: bold; margin: .5em 0 .2em; }
.hidden-work .hidden-tag { margin: .2em 0; }
.hidden-work .hidden-action { border-top: 1px solid #777; margin-top: .8em; padding-top: .5em; }
.hidden-work .hidden-action a { font-weight: bold; }
]]

return M
