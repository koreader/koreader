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
        assert.is_truthy(dialog.text:find("Could not fetch", 1, true))
    end)

    it("stops listing subfolders when cancelled", function()
        server.sync_recursive = true
        local calls = 0
        cloud.providers.test.listFolder = function(url)
            calls = calls + 1
            dialog.cancel_callback()
            return listings[url]
        end
        cloud:syncCloud(item)
        assert.equals(1, calls)
        assert.equals("Download cancelled.", dialog.text)
        assert.is_nil(lfs.attributes(dir .. "/book.epub"))
    end)

    it("weights progress by the bytes to download across folders", function()
        server.sync_recursive = true
        listings[folder.url] = {
            { is_file = true, text = "large.epub", url = "large", filesize = 12 },
            { is_file = true, text = "skip.epub", url = "skip", filesize = 4 },
        }
        assert(lfs.mkdir(dir .. "/Books"))
        assert(util.writeToFile("skip", dir .. "/Books/skip.epub"))
        local clock = require("mock_time")
        clock:install()
        local samples = {}
        cloud.providers.test.downloadFile = function(url, path, progress)
            local data = url == book.url and "book" or "abcdefghijkl"
            clock:increase(1)
            progress(#data / 2)
            table.insert(samples, { dialog.progress_bar.percentage, dialog.progress_left.text, dialog.progress_right.text })
            progress(#data)
            assert(util.writeToFile(data, path))
            return 200
        end

        cloud:syncCloud(item)
        clock:uninstall()
        assert.same({
            { 2 / 16, "2 B/s", "2 B / 16 B" },
            { 10 / 16, "8 B/s", "10 B / 16 B" },
        }, samples)
    end)

    it("uses file counts for an all-empty batch", function()
        listings[""] = { { is_file = true, text = "empty.epub", url = "empty", filesize = 0 } }
        local total
        cloud.providers.test.downloadFile = function(_, path)
            total = dialog.progress_max
            assert(util.writeToFile("", path))
            return 200
        end
        cloud:syncCloud(item)
        assert.equals(1, total)
    end)

    it("falls back to file counts when a later size is missing and preserves books on cancellation", function()
        server.sync_recursive = true
        local existing = dir .. "/Books/book.epub"
        assert(lfs.mkdir(dir .. "/Books"))
        assert(util.writeToFile("old", existing))
        listings[folder.url] = { book, { is_file = true, text = "next.epub", url = "next" } }
        local calls, percentage, amount, keep_downloading = 0
        cloud.providers.test.downloadFile = function(url, path, progress)
            calls = calls + 1
            assert.equals(book.url, url)
            if calls == 1 then
                assert(util.writeToFile("book", path))
                return 200
            end
            assert(util.writeToFile("bo", path))
            assert.is_true(progress(2))
            percentage = dialog.progress_bar.percentage
            dialog:redrawProgressbar()
            amount = dialog.progress_right.text
            dialog.cancel_callback()
            keep_downloading = progress(3)
        end

        cloud:syncCloud(item)
        assert.equals(2, calls)
        assert.equals(0.5, percentage)
        assert.equals("6 B", amount)
        assert.is_false(keep_downloading)
        assert.equals("book", util.readFromFile(dir .. "/book.epub"))
        assert.equals("old", util.readFromFile(existing))
        assert.equals("Download cancelled.\nDownloaded 1 file.", dialog.text)
        for name in lfs.dir(dir .. "/Books") do
            assert.is_nil(name:match("%.part$"))
        end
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
