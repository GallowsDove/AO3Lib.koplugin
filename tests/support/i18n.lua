-- Minimal KOReader translation helpers for standalone tests.
package.loaded.gettext = package.loaded.gettext or function(text)
    return text
end
local ffi_util = package.loaded["ffi/util"] or {}
ffi_util.template = function(text, ...)
    local args = { ... }
    return (text:gsub("%%(%d)", function(i)
        return tostring(args[tonumber(i)])
    end))
end
package.loaded["ffi/util"] = ffi_util
