describe("Cloud storage folder sync", function()
    local CloudStorage, Trapper, UIManager, ffiUtil, lfs, util
    local cloud, server, listings, dir, dialog
    local item = { server_idx = 1 }
    local book = { is_file = true, text = "book.epub", url = "file-id", filesize = 4 }
    local folder = { is_folder = true, text = "Books/", url = "folder-id" }

    setup(function()
        require("commonrequire")
        CloudStorage = dofile("plugins/cloudstorage.koplugin/cloudstorage.lua")
        Trapper = require("ui/trapper")
        UIManager = require("ui/uimanager")
        ffiUtil = require("ffi/util")
        lfs = require("libs/libkoreader-lfs")
        util = require("util")
    end)

    before_each(function()
        dir = os.tmpname()
        os.remove(dir)
        assert(lfs.mkdir(dir))
        server = { type = "test", name = "Test", sync_source_folder = "/", sync_dest_folder = dir }
        listings = { [""] = { book, folder }, [folder.url] = { book } }
        local visited
        local provider = {
            run = function(callback)
                visited = {}
                callback()
            end,
            listFolder = function(url, include_folders)
                assert.is_nil(visited[url])
                visited[url] = true
                assert.equals(server.sync_recursive, include_folders)
                return listings[url]
            end,
            downloadFile = function(url, path)
                assert.equals(book.url, url)
                assert(util.writeToFile("book", path))
                return 200
            end,
        }
        cloud = CloudStorage:extend{ servers = { server }, providers = { test = provider }, _manager = {} }
        stub(Trapper, "wrap", function(_, callback) callback() end)
        stub(UIManager, "show", function(_, widget) dialog = widget end)
    end)

    after_each(function()
        UIManager.show:revert()
        Trapper.wrap:revert()
        if lfs.symlinkattributes(dir .. "/Books", "mode") == "link" then
            os.remove(dir .. "/Books")
        end
        ffiUtil.purgeDir(dir)
    end)

    it("downloads only top-level files until subfolders are enabled", function()
        cloud:syncCloud(item)
        assert.equals("book", util.readFromFile(dir .. "/book.epub"))
        assert.is_nil(lfs.attributes(dir .. "/Books"))

        cloud:showSyncSettingsDialog(item)
        local button = dialog.buttons[#dialog.buttons][1]
        assert.is_falsy(button.checked_func())
        button.callback()
        assert.is_true(button.checked_func())
        assert.is_true(cloud._manager.updated)
        dialog:free()
        cloud:syncCloud(item)
        assert.equals("book", util.readFromFile(dir .. "/Books/book.epub"))
    end)

    it("preserves paths below the source, skips same-size files and visits each folder once", function()
        server.sync_source_folder = "/source"
        server.sync_recursive = true
        listings["/source"] = { book, folder }
        listings[folder.url] = { book, { is_folder = true, text = "More/", url = "more-id" } }
        listings["more-id"] = { book, { is_folder = true, text = "loop/", url = "/source" } }
        assert(util.writeToFile("old", dir .. "/book.epub"))

        cloud:syncCloud(item)
        assert.equals("book", util.readFromFile(dir .. "/book.epub"))
        assert.equals("book", util.readFromFile(dir .. "/Books/book.epub"))
        assert.equals("book", util.readFromFile(dir .. "/Books/More/book.epub"))
        assert(util.writeToFile("keep", dir .. "/Books/book.epub"))
        cloud:syncCloud(item)
        assert.equals("keep", util.readFromFile(dir .. "/Books/book.epub"))
    end)

    it("aborts before downloading if a subfolder cannot be listed", function()
        server.sync_recursive = true
        listings[folder.url] = nil
        cloud:syncCloud(item)
        assert.is_nil(lfs.attributes(dir .. "/book.epub"))
        assert.stub(UIManager.show).was.called(1)
    end)

    it("rejects unsafe and conflicting paths before downloading", function()
        server.sync_recursive = true
        for _, name in ipairs({ "../", "a/b/", [[a\b/]], "book.epub/" }) do
            listings[""] = { book, { is_folder = true, text = name, url = folder.url } }
            cloud:syncCloud(item)
            assert.is_nil(lfs.attributes(dir .. "/book.epub"))
        end
        assert(lfs.link(dir, dir .. "/Books", true))
        listings[""] = { book, folder }
        cloud:syncCloud(item)
        assert.is_nil(lfs.attributes(dir .. "/book.epub"))
    end)
end)
