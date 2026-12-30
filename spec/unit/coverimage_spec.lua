describe("CoverImage plugin", function()
    local CoverImage, FileManagerBookInfo, ffiutil, lfs
    local temp_dir, cover_path
    local plugin, doc_settings, cache_file

    setup(function()
        require("commonrequire")
        FileManagerBookInfo = require("apps/filemanager/filemanagerbookinfo")
        ffiutil = require("ffi/util")
        lfs = require("libs/libkoreader-lfs")
        CoverImage = dofile("plugins/coverimage.koplugin/main.lua")
    end)

    before_each(function()
        temp_dir = os.tmpname()
        os.remove(temp_dir)
        lfs.mkdir(temp_dir)
        cover_path = temp_dir .. "/cover.png"

        G_reader_settings:makeTrue("cover_image_enabled")
        G_reader_settings:saveSetting("cover_image_path", cover_path)
        G_reader_settings:saveSetting("cover_image_cache_path", temp_dir .. "/cache/")
        G_reader_settings:delSetting("cover_image_last_applied")

        doc_settings = {
            nilOrFalse = function() return true end,
            getCustomCoverFile = function() return false end,
        }
        plugin = CoverImage:new{
            ui = {
                document = { file = temp_dir .. "/sample.epub" },
                doc_settings = doc_settings,
                menu = { registerToMainMenu = function() end },
            },
        }
        cache_file = plugin:getCacheFile()
        local fh = assert(io.open(cache_file, "wb"))
        fh:write("cached-cover")
        fh:close()

        stub(FileManagerBookInfo, "getCoverImage")
        stub(plugin, "updatePocketBookBootLogo")
        spy.on(ffiutil, "copyFile")
    end)

    after_each(function()
        FileManagerBookInfo.getCoverImage:revert()
        ffiutil.copyFile:revert()
        ffiutil.purgeDir(temp_dir)
    end)

    it("should apply a cached cover without decoding", function()
        plugin:createCoverImage(doc_settings)

        assert.stub(FileManagerBookInfo.getCoverImage).was_not_called()
        assert.spy(ffiutil.copyFile).was_called_with(cache_file, cover_path)
        assert.stub(plugin.updatePocketBookBootLogo).was_called(1)
    end)

    it("should not reapply the cover it applied last", function()
        plugin:createCoverImage(doc_settings)
        plugin:createCoverImage(doc_settings)

        assert.spy(ffiutil.copyFile).was_called(1)
        assert.stub(plugin.updatePocketBookBootLogo).was_called(1)
    end)

    it("should reapply the cover after cleanup", function()
        plugin:createCoverImage(doc_settings)
        plugin:cleanUpImage()
        plugin:createCoverImage(doc_settings)

        assert.spy(ffiutil.copyFile).was_called(2)
        assert.stub(plugin.updatePocketBookBootLogo).was_called(2)
    end)
end)
