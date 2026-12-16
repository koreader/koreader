describe("CoverImage plugin", function()
    local CoverImage
    local DocSettings
    local FileManagerBookInfo
    local G_reader_settings_backup
    local UIManager
    local Widget
    local ffiutil
    local lfs
    local util

    local temp_dir
    local cover_path
    local cache_dir
    local fallback_path
    local book_path

    local function writeFile(path, content)
        local dir = path:match("^(.*)/[^/]+$")
        if dir and lfs.attributes(dir, "mode") ~= "directory" then
            util.makePath(dir)
        end
        local fh = assert(io.open(path, "wb"))
        fh:write(content)
        fh:close()
    end

    local function readFile(path)
        local fh = assert(io.open(path, "rb"))
        local content = fh:read("*a")
        fh:close()
        return content
    end

    local function makeDocSettings(excluded)
        return {
            nilOrFalse = function(_, key)
                if key == "exclude_cover_image" then
                    return not excluded
                end
                return true
            end,
        }
    end

    local function createPlugin(doc_path)
        return CoverImage:new{
            ui = {
                document = {
                    file = doc_path or book_path,
                },
                doc_settings = makeDocSettings(false),
                menu = {
                    registerToMainMenu = function() end,
                },
            },
        }
    end

    setup(function()
        require("commonrequire")
        DocSettings = require("docsettings")
        FileManagerBookInfo = require("apps/filemanager/filemanagerbookinfo")
        UIManager = require("ui/uimanager")
        Widget = require("ui/widget/widget")
        ffiutil = require("ffi/util")
        lfs = require("libs/libkoreader-lfs")
        util = require("util")
        CoverImage = dofile("plugins/coverimage.koplugin/main.lua")
    end)

    before_each(function()
        temp_dir = "/tmp/koreader_coverimage_spec_" .. tostring(os.time()) .. "_" .. tostring(math.random(100000, 999999))
        cover_path = temp_dir .. "/cover.png"
        cache_dir = temp_dir .. "/cache/"
        fallback_path = temp_dir .. "/fallback.png"
        book_path = temp_dir .. "/books/sample.epub"
        util.makePath(temp_dir .. "/books")
        util.makePath(cache_dir)
        writeFile(book_path, "dummy-book")
        writeFile(fallback_path, "fallback-bytes")

        G_reader_settings_backup = {
            cover_image_enabled = G_reader_settings:readSetting("cover_image_enabled"),
            cover_image_path = G_reader_settings:readSetting("cover_image_path"),
            cover_image_cache_path = G_reader_settings:readSetting("cover_image_cache_path"),
            cover_image_fallback = G_reader_settings:readSetting("cover_image_fallback"),
            cover_image_fallback_path = G_reader_settings:readSetting("cover_image_fallback_path"),
            cover_image_background = G_reader_settings:readSetting("cover_image_background"),
            cover_image_format = G_reader_settings:readSetting("cover_image_format"),
            cover_image_last_applied = G_reader_settings:readSetting("cover_image_last_applied"),
        }

        G_reader_settings:makeTrue("cover_image_enabled")
        G_reader_settings:saveSetting("cover_image_path", cover_path)
        G_reader_settings:saveSetting("cover_image_cache_path", cache_dir)
        G_reader_settings:makeFalse("cover_image_fallback")
        G_reader_settings:saveSetting("cover_image_fallback_path", fallback_path)
        G_reader_settings:saveSetting("cover_image_background", "none")
        G_reader_settings:saveSetting("cover_image_format", "auto")
        G_reader_settings:delSetting("cover_image_last_applied")
    end)

    after_each(function()
        for k, v in pairs(G_reader_settings_backup) do
            if v == nil then
                G_reader_settings:delSetting(k)
            else
                G_reader_settings:saveSetting(k, v)
            end
        end
        if temp_dir and lfs.attributes(temp_dir, "mode") == "directory" then
            ffiutil.purgeDir(temp_dir)
        end
    end)

    it("should copy from cache without decoding when cover is cached and not yet applied", function()
        local plugin = createPlugin()
        local custom_stub = stub(DocSettings, "findCustomCoverFile", nil)
        local get_cover_stub = stub(FileManagerBookInfo, "getCoverImage", function()
            error("getCoverImage should not be called on cache hit")
        end)
        local boot_spy = stub(plugin, "updatePocketBookBootLogo")
        local copy_spy = spy.on(ffiutil, "copyFile")
        finally(function()
            copy_spy:revert()
            boot_spy:revert()
            get_cover_stub:revert()
            custom_stub:revert()
        end)

        local cache_file = plugin:getCacheFile(nil)
        writeFile(cache_file, "cached-cover-payload")

        plugin:createCoverImage(makeDocSettings(false))

        assert.spy(get_cover_stub).was_not_called()
        assert.spy(copy_spy).was_called_with(cache_file, cover_path)
        assert.spy(boot_spy).was_called(1)
        assert.are.same("cached-cover-payload", readFile(cover_path))
        assert.is_true(plugin:isCoverUpToDate(cache_file))
    end)

    it("should skip copy and boot logo update when applied cover matches cache and stat", function()
        local plugin = createPlugin()
        local custom_stub = stub(DocSettings, "findCustomCoverFile", nil)
        local get_cover_stub = stub(FileManagerBookInfo, "getCoverImage", nil)
        local boot_spy = stub(plugin, "updatePocketBookBootLogo")
        finally(function()
            boot_spy:revert()
            get_cover_stub:revert()
            custom_stub:revert()
        end)

        local cache_file = plugin:getCacheFile(nil)
        writeFile(cache_file, "cached-cover-payload")

        -- First application populates cover_path and cover_image_last_applied.
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(boot_spy).was_called(1)
        assert.spy(get_cover_stub).was_not_called()

        local copy_spy = spy.on(ffiutil, "copyFile")
        local touch_spy = spy.on(lfs, "touch")
        finally(function()
            touch_spy:revert()
            copy_spy:revert()
        end)

        -- Second run on same book should touch cache but skip copy and boot logo update.
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(get_cover_stub).was_not_called()
        assert.spy(touch_spy).was_called_with(cache_file)
        assert.spy(copy_spy).was_not_called()
        assert.spy(boot_spy).was_called(1)
    end)

    it("should tolerate FAT32 2-second mtime truncation across remount", function()
        local plugin = createPlugin()
        local custom_stub = stub(DocSettings, "findCustomCoverFile", nil)
        local get_cover_stub = stub(FileManagerBookInfo, "getCoverImage", function()
            error("getCoverImage should not be called on cache hit")
        end)
        local boot_spy = stub(plugin, "updatePocketBookBootLogo")
        finally(function()
            boot_spy:revert()
            get_cover_stub:revert()
            custom_stub:revert()
        end)

        local cache_file = plugin:getCacheFile(nil)
        writeFile(cache_file, "cached-cover-payload")
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(boot_spy).was_called(1)

        local attr = lfs.attributes(cover_path)
        local even_mtime = attr.modification - (attr.modification % 2)
        lfs.touch(cover_path, even_mtime, even_mtime)
        G_reader_settings:saveSetting("cover_image_last_applied", {
            cache_file = cache_file,
            cover_image_path = cover_path,
            size = attr.size,
            modification = even_mtime + 1,
        })

        local copy_spy = spy.on(ffiutil, "copyFile")
        finally(function()
            copy_spy:revert()
        end)

        assert.is_true(plugin:isCoverUpToDate(cache_file))
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(copy_spy).was_not_called()
        assert.spy(boot_spy).was_called(1)

        lfs.touch(cover_path, even_mtime + 2, even_mtime + 2)
        assert.is_false(plugin:isCoverUpToDate(cache_file))
    end)

    it("should re-apply cached cover when cover file is externally modified or removed", function()
        local plugin = createPlugin()
        local custom_stub = stub(DocSettings, "findCustomCoverFile", nil)
        local get_cover_stub = stub(FileManagerBookInfo, "getCoverImage", nil)
        local boot_spy = stub(plugin, "updatePocketBookBootLogo")
        finally(function()
            boot_spy:revert()
            get_cover_stub:revert()
            custom_stub:revert()
        end)

        local cache_file = plugin:getCacheFile(nil)
        writeFile(cache_file, "cached-cover-payload")
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(boot_spy).was_called(1)

        -- Modify content size externally.
        writeFile(cover_path, "changed")
        assert.is_false(plugin:isCoverUpToDate(cache_file))
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(boot_spy).was_called(2)
        assert.are.same("cached-cover-payload", readFile(cover_path))

        -- Modify mtime externally while keeping identical bytes/size.
        local orig_mtime = lfs.attributes(cover_path, "modification")
        lfs.touch(cover_path, orig_mtime - 60, orig_mtime - 60)
        assert.is_false(plugin:isCoverUpToDate(cache_file))
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(boot_spy).was_called(3)

        -- Remove cover file externally.
        os.remove(cover_path)
        assert.is_false(plugin:isCoverUpToDate(cache_file))
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(boot_spy).was_called(4)
        assert.are.same("cached-cover-payload", readFile(cover_path))
    end)

    it("should clear applied cover tracking on cleanup, migrate, and write error", function()
        local plugin = createPlugin()
        local custom_stub = stub(DocSettings, "findCustomCoverFile", nil)
        local boot_spy = stub(plugin, "updatePocketBookBootLogo")
        finally(function()
            boot_spy:revert()
            custom_stub:revert()
        end)

        local cache_file = plugin:getCacheFile(nil)
        writeFile(cache_file, "cached-cover-payload")
        plugin:createCoverImage(makeDocSettings(false))
        assert.is_table(G_reader_settings:readSetting("cover_image_last_applied"))

        -- Cleanup removes cover_path (when fallback disabled) and clears applied cover state.
        plugin:cleanUpImage()
        assert.is_nil(G_reader_settings:readSetting("cover_image_last_applied"))
        assert.is_nil(lfs.attributes(cover_path, "mode"))

        -- Re-apply then migrate clears applied cover state.
        plugin:createCoverImage(makeDocSettings(false))
        assert.is_table(G_reader_settings:readSetting("cover_image_last_applied"))
        local migrated_path = temp_dir .. "/migrated_cover.png"
        plugin:migrateCover(cover_path, migrated_path)
        assert.is_nil(G_reader_settings:readSetting("cover_image_last_applied"))
        assert.are.same("cached-cover-payload", readFile(migrated_path))

        -- Write failure clears applied cover state and does not populate cache or update boot logo.
        G_reader_settings:saveSetting("cover_image_last_applied", {
            cache_file = cache_file,
            cover_image_path = cover_path,
            size = 1,
            modification = 1,
        })
        os.remove(cache_file)
        plugin.cover_image_path = cover_path
        local mock_bb = {
            getWidth = function() return 120 end,
            getHeight = function() return 160 end,
            writeToFile = function() return false end,
            free = spy.new(function() end),
        }
        local get_cover_stub = stub(FileManagerBookInfo, "getCoverImage", mock_bb, nil)
        local show_stub = stub(UIManager, "show")
        finally(function()
            show_stub:revert()
            get_cover_stub:revert()
        end)

        local calls_before = #boot_spy.calls
        plugin:createCoverImage(makeDocSettings(false))
        assert.spy(show_stub).was_called(1)
        assert.spy(mock_bb.free).was_called(1)
        assert.is_nil(G_reader_settings:readSetting("cover_image_last_applied"))
        assert.is_nil(lfs.attributes(cache_file, "mode"))
        assert.are.equal(calls_before, #boot_spy.calls)
    end)

    it("should reuse embedded cache and free decoded image when custom cover falls back", function()
        local plugin = createPlugin()
        local custom_cover = temp_dir .. "/books/cover.jpg"
        writeFile(custom_cover, "corrupt-custom-cover")

        local embedded_cache = plugin:getCacheFile(nil)
        writeFile(embedded_cache, "embedded-cached-bytes")

        local fake_bb = {
            free = spy.new(function() end),
        }
        local custom_stub = stub(DocSettings, "findCustomCoverFile", custom_cover)
        local get_cover_stub = stub(FileManagerBookInfo, "getCoverImage", fake_bb, nil)
        local boot_spy = stub(plugin, "updatePocketBookBootLogo")
        local copy_spy = spy.on(ffiutil, "copyFile")
        finally(function()
            copy_spy:revert()
            boot_spy:revert()
            get_cover_stub:revert()
            custom_stub:revert()
        end)

        plugin:createCoverImage(makeDocSettings(false))

        assert.spy(get_cover_stub).was_called(1)
        assert.spy(fake_bb.free).was_called(1)
        assert.spy(copy_spy).was_called_with(embedded_cache, cover_path)
        assert.spy(boot_spy).was_called(1)
        assert.are.same("embedded-cached-bytes", readFile(cover_path))
        assert.is_true(plugin:isCoverUpToDate(embedded_cache))
    end)

    it("should defer onReaderReady past first paint and cancel cleanly on close", function()
        local plugin = createPlugin()
        local dummy_widget = Widget:new{}
        UIManager:show(dummy_widget)
        local create_spy = stub(plugin, "createCoverImage")
        finally(function()
            plugin:cancelPendingCover()
            create_spy:revert()
            UIManager:close(dummy_widget)
            UIManager:quit()
            UIManager._exit_code = nil
        end)

        local doc_settings = makeDocSettings(false)

        -- Cancel before first UI tick fires.
        plugin:onReaderReady(doc_settings)
        assert.spy(create_spy).was_not_called()
        plugin:onCloseDocument()
        fastforward_ui_events()
        fastforward_ui_events()
        assert.spy(create_spy).was_not_called()

        -- Cancel deterministically between tick 1 (wrapper) and tick 2 (inner action).
        plugin:onReaderReady(doc_settings)
        local wrapper = plugin.pending_cover_wrapper
        assert.is_not_nil(wrapper)
        UIManager:unschedule(wrapper)
        wrapper()
        assert.spy(create_spy).was_not_called()
        plugin:onCloseDocument()
        fastforward_ui_events()
        fastforward_ui_events()
        assert.spy(create_spy).was_not_called()

        -- Uncancelled onReaderReady runs createCoverImage after tickAfterNext completes.
        plugin:onReaderReady(doc_settings)
        assert.spy(create_spy).was_not_called()
        fastforward_ui_events()
        fastforward_ui_events()
        assert.spy(create_spy).was_called(1)
        assert.spy(create_spy).was_called_with(plugin, doc_settings)
    end)
end)
