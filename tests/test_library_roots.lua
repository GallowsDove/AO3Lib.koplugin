package.path = "./?.lua;" .. package.path
local download, home = nil, "/home"
package.loaded["ao3lib.core.config"] = {
    readSetting = function(_, key)
        assert(key == "fanfic_folder_path")
        return download
    end,
}
package.loaded["apps/filemanager/filemanagerutil"] = {
    getHomeFolder = function()
        return home
    end,
}
local Roots = require("ao3lib.library.roots")
local roots, destination = Roots.configured()
assert(
    #roots == 1 and roots[1] == "/home" and not destination,
    "Home must remain scannable without becoming the destination"
)
download, home = "/books", ""
roots, destination = Roots.configured()
assert(#roots == 1 and roots[1] == download and destination == download)
home = "/home"
roots = Roots.configured()
assert(roots[1] == download and roots[2] == home)
assert(Roots.signature(roots) ~= Roots.signature({ home, download }))
assert(Roots.signature({ "/a|/b" }) ~= Roots.signature({ "/a", "/b" }))

package.loaded["ffi/util"] = {
    realpath = function(path)
        if path == "/alias" then return "/books///" end
    end,
}
local normalized = Roots.normalize({ "/alias", "", "/other/" })
assert(#normalized == 2 and normalized[1] == "/books" and normalized[2] == "/other")
assert(Roots.contains(normalized, "/books/a.epub") and Roots.contains(normalized, "/other/one/b.epub"))
assert(not Roots.contains(normalized, "/books2/a.epub"))
assert(Roots.contains({ "/" }, "/a.epub") and not Roots.contains({ "/" }, "relative.epub"))
assert(not Roots.contains({ "" }, "/a.epub"))
local function available(root)
    return root == "/books/nested"
end
assert(not Roots.contains({ "/books/" }, "/books/a.epub", available))
assert(Roots.contains({ "/books", "/books/nested" }, "/books/nested/a.epub", available))
print("PASS: configured library folders, destination, signatures, aliases and directory boundaries")
