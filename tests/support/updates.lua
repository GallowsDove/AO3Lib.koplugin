dofile("tests/support/i18n.lua")
package.path = "./?.lua;" .. package.path
local function stub(name, t)
    package.loaded[name] = t
end
stub("ao3lib.core.config", {
    readSetting = function(_, key, default)
        if key == "update_check_delay_seconds" then return 9 end
        return default
    end,
})
local function copy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do
        out[k] = copy(v)
    end
    return out
end
stub("util", {
    tableDeepCopy = copy,
    trim = function(s)
        return s:match("^%s*(.-)%s*$")
    end,
})
stub("logger", {})
local files, epubs, saved, remote = {}, {}, {}, {}
local H = { checks = 0, downloads = 0, saves = 0 }
local Reader = { instance = nil }
stub("apps/reader/readerui", Reader)
stub("lib/bookshelf_reader_park", {
    parkedFile = function()
        return H.parked
    end,
})
stub("libs/libkoreader-lfs", {
    attributes = function(path)
        return copy(files[path])
    end,
    symlinkattributes = function(path)
        return copy(files[path])
    end,
})
stub("ao3lib.library.epub", {
    read = function(path)
        return copy(epubs[path])
    end,
})
stub("ao3lib.library.history", {
    get = function(id)
        return copy(saved[tostring(id)])
    end,
    update = function(work)
        H.saves = H.saves + 1
        saved[tostring(work.id)] = copy(work)
        if H.fail_save then return nil, "disk full" end
        return true
    end,
    save = function()
        if H.fail_save then return nil, "disk full" end
        return true
    end,
})
local client = {
    getWorkMetadata = function(_, id)
        H.checks = H.checks + 1
        local value = remote[tostring(id)]
        if value.throw then error("parser failure") end
        return value.success == false and copy(value) or { success = true, work_metadata = copy(value) }
    end,
    downloadEpub = function(_, url, path, replace, before_commit)
        H.downloads = H.downloads + 1
        assert(replace and url:find("https://", 1, true))
        if H.fail_download then return { success = false, error = "Download interrupted" } end
        if H.change_during_download then files[path].size = files[path].size + 1 end
        local allowed, reason = before_commit()
        if not allowed then return { success = false, error = reason } end
        files[path].size = files[path].size + 10
        files[path].modification = files[path].modification + 1
        for _, work in pairs(remote) do
            if work.epub_link == url then
                epubs[path] = copy(work)
                epubs[path].path = path
            end
        end
        return { success = true, filepath = path }
    end,
}
package.preload["ao3lib.ao3.client"] = function()
    return client
end
local function fixture(id, chapters)
    id = tostring(id)
    local path = "/books/" .. id .. ".epub"
    files[path] = { mode = "file", size = 100, modification = 1, change = 1 }
    epubs[path] = {
        id = id,
        path = path,
        title = "Work " .. id,
        author = "Writer",
        chapters = chapters or "2/3",
        wordcount = "1,000",
        updated = "2026-01-01",
    }
    saved[id] = copy(epubs[path])
    saved[id].last_accessed = "2025-01-01"
    saved[id].chapter_data =
        { { id = "10", name = "First", read = true }, { id = "20", name = "Second", read = false } }
    remote[id] = {
        id = id,
        title = "Work " .. id,
        author = "Writer",
        chapters = "3/3",
        wordcount = "2,000",
        updated = "2026-02-01",
        epub_link = "https://example.test/" .. id .. ".epub",
        chapterData = { { id = "10" }, { id = "20" }, { id = "30" } },
    }
    return copy(saved[id])
end

H.files, H.epubs, H.saved, H.remote = files, epubs, saved, remote
H.Reader, H.client, H.fixture = Reader, client, fixture

function H.setupReview(schedule)
    H.connected = true
    local shown = {}
    local UI = {
        show = function(_, widget)
            shown[#shown + 1] = widget
        end,
        close = function() end,
        setDirty = function() end,
        scheduleIn = function(_, delay, callback)
            if schedule then schedule(delay, callback) end
        end,
    }
    stub("ui/uimanager", UI)
    stub("ui/network/manager", {
        isConnected = function()
            return H.connected
        end,
        runWhenConnected = function(_, callback)
            H.pending_connection = callback
        end,
    })
    local Class = {
        new = function(self, args)
            return setmetatable(args, { __index = self })
        end,
        updateItems = function() end,
    }
    for _, name in ipairs({ "menu", "infomessage", "textviewer", "notification", "buttondialog" }) do
        stub("ui/widget/" .. name, Class)
    end
    stub("ao3lib.core.config", {
        readSetting = function()
            return "/books"
        end,
    })
    stub("apps/filemanager/filemanagerutil", {
        getHomeFolder = function()
            return "/home"
        end,
    })
    stub("ao3lib.updates.store", {
        load = function()
            return copy(H.persisted)
        end,
        save = function(state)
            H.persisted = copy(state)
        end,
        flush = function(state)
            H.persisted = copy(state)
            return true
        end,
    })
    stub("ui/bidi", {
        mirroredUILayout = function()
            return false
        end,
    })
    stub("ao3lib.ui.update_review_header", {
        new = function()
            return {
                update = function(self, model)
                    self.model = model
                end,
            }
        end,
    })

    return shown
end
return H
