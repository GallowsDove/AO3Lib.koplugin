local T = require("ffi/util").template
local UI = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local _ = require("gettext")
local M = {}

function M.show()
    local roots = require("ao3lib.library.roots").configured()
    local cache = require("ao3lib.library.local_cache")
    local revision = cache.fileRevision()
    local cancelled, scan = false, nil
    local dialog = InfoMessage:new({
        text = _("Scanning downloaded AO3 EPUBs…\n\nTap or press Back to cancel."),
        dismiss_callback = function()
            cancelled = true
            if scan and scan.cancel then scan.cancel() end
        end,
    })
    UI:show(dialog)
    scan = require("ao3lib.library.discovery").scan(roots, function(works, err)
        if cancelled then return end
        dialog.dismiss_callback = nil
        UI:close(dialog)
        if err then
            UI:show(InfoMessage:new({ text = T(_("Could not finish the library scan: %1"), err) }))
            return
        end
        if revision ~= cache.fileRevision() then
            UI:show(InfoMessage:new({
                text = _("The library changed during the scan. Please rescan to update the full list."),
            }))
            return
        end
        cache.put(roots, works)
        local sources = package.loaded["ao3lib.bookshelf.sources"]
        if sources then sources.acceptScan(roots, works) end
        local count = 0
        for _ in pairs(works) do
            count = count + 1
        end
        UI:show(InfoMessage:new({ text = T(_("Library scan complete: %1 AO3 works found."), count) }))
    end, function()
        return cancelled
    end, { skip_merge = true })
    return dialog
end

return M
