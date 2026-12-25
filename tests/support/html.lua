-- Small DOM fixture with explicit selector results.
local M = {}
function M.node(attrs, content, selectors, parent)
    return {
        attributes = attrs or {},
        parent = parent,
        getcontent = function()
            return content or ""
        end,
        select = function(_, selector)
            return (selectors or {})[selector] or {}
        end,
    }
end

return M
