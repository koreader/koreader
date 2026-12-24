describe("ReaderAnnotation export and import", function()
    local orig_device_id, ReaderAnnotation, Notification, lfs, filepath, annotation

    setup(function()
        require("commonrequire")
        orig_device_id = G_reader_settings:readSetting("device_id", "target")
        ReaderAnnotation = require("apps/reader/modules/readerannotation")
        Notification = require("ui/widget/notification")
        lfs = require("libs/libkoreader-lfs")
        filepath = require("datastorage"):getDataDir() .. "/readerannotation.annotations.lua"
    end)

    before_each(function()
        G_reader_settings:saveSetting("device_id", "source")
        stub(Notification, "notify")
        os.remove(filepath)
        os.remove(filepath .. ".old")
        annotation = ReaderAnnotation:extend{
            annotations = {},
            ui = { paging = true },
            getExportAnnotationsFilepath = function() return filepath end,
        }
    end)

    after_each(function()
        G_reader_settings:saveSetting("device_id", orig_device_id)
        Notification.notify:revert()
        os.remove(filepath)
        os.remove(filepath .. ".old")
    end)

    local function export_empty()
        annotation:onExportAnnotations()
        G_reader_settings:saveSetting("device_id", "target")
    end

    it("should replace a previous export after deleting the last annotation", function()
        G_reader_settings:saveSetting("annotations_export_on_closing", false)
        annotation.annotations = {{ page = 1, datetime = "2020-01-01 00:00:00" }}
        annotation:onExportAnnotations()
        assert.are.equal(1, #dofile(filepath).annotations)
        annotation.annotations = {}
        annotation:onExportAnnotations()
        local exported = dofile(filepath)
        assert.are.same({}, exported.annotations)
        assert.are.equal("source", exported.device_id)
        assert.is_string(exported.datetime)
        assert.is_true(exported.paging)
    end)

    it("should not automatically export an empty snapshot on closing when enabled", function()
        G_reader_settings:saveSetting("annotations_export_on_closing", true)
        annotation:onExportAnnotations(true)
        assert.is_nil(lfs.attributes(filepath, "mode"))
    end)

    it("should not export on closing when disabled", function()
        G_reader_settings:saveSetting("annotations_export_on_closing", false)
        annotation.annotations = {{ page = 1, datetime = "2020-01-01 00:00:00" }}
        annotation:onExportAnnotations(true)
        assert.is_nil(lfs.attributes(filepath, "mode"))
    end)

    it("should preserve the previous export when closing an empty book", function()
        G_reader_settings:saveSetting("annotations_export_on_closing", true)
        annotation.annotations = {{ page = 1, datetime = "2020-01-01 00:00:00" }}
        annotation:onExportAnnotations(true)
        annotation.annotations = {}
        annotation:onExportAnnotations(true)
        assert.are.equal(1, #dofile(filepath).annotations)
    end)

    it("should remove older annotations but preserve newer ones on empty import", function()
        G_reader_settings:saveSetting("annotations_export_on_closing", true)
        export_empty()
        local newer = { page = 2, datetime = "2099-01-01 00:00:00" }
        local updated = { page = 3, datetime = "2020-01-01 00:00:00", datetime_updated = "2099-01-01 00:00:00" }
        annotation.annotations = {
            { page = 1, datetime = "2020-01-01 00:00:00" }, newer, updated,
        }
        assert.is_true(annotation:importAnnotations())
        assert.are.same({ newer, updated }, annotation.annotations)
        assert.is_nil(lfs.attributes(filepath, "mode"))
    end)

    it("should keep all local annotations when importing an empty snapshot in keep-all mode", function()
        G_reader_settings:saveSetting("annotations_export_on_closing", true)
        export_empty()
        G_reader_settings:saveSetting("annotations_export_keep_all_on_import", true)
        annotation.annotations = {{ page = 1, datetime = "2020-01-01 00:00:00" }}
        assert.is_true(annotation:importAnnotations())
        assert.are.equal(1, #annotation.annotations)
    end)

    it("should leave annotations unchanged when no import file exists", function()
        annotation.annotations = {{ page = 1, datetime = "2020-01-01 00:00:00" }}
        assert.is_nil(annotation:importAnnotations())
        assert.are.equal(1, #annotation.annotations)
    end)

    it("should ignore an empty snapshot from the same device", function()
        G_reader_settings:saveSetting("annotations_export_on_closing", true)
        annotation:onExportAnnotations()
        annotation.annotations = {{ page = 1, datetime = "2020-01-01 00:00:00" }}
        assert.is_nil(annotation:importAnnotations())
        assert.are.equal(1, #annotation.annotations)
        assert.are.equal("file", lfs.attributes(filepath, "mode"))
    end)

    it("should import an empty rolling snapshot", function()
        G_reader_settings:saveSetting("annotations_export_on_closing", true)
        G_reader_settings:saveSetting("annotations_export_keep_all_on_import", false)
        annotation.ui = { rolling = true }
        export_empty()
        annotation.annotations = {{ page = "/body/p[1]", datetime = "2020-01-01 00:00:00" }}
        assert.is_true(annotation:importAnnotations())
        assert.are.same({}, annotation.annotations)
    end)

end)

describe("ReaderAnnotation sorting", function()
    local readerui

    setup(function()
        require("commonrequire")
        disable_plugins()
        local DocumentRegistry = require("document/documentregistry")
        local ReaderUI = require("apps/reader/readerui")
        local Screen = require("device").screen
        readerui = ReaderUI:new{
            dimen = Screen:getSize(),
            document = DocumentRegistry:openDocument("spec/front/unit/data/juliet.epub"),
        }
    end)

    teardown(function()
        readerui:onClose()
    end)

    it("should sort page bookmarks located at the same position", function()
        local page = readerui.document:getXPointer()
        local bookmarks = {
            { page = page, datetime = "2020-01-02 00:00:00" },
            { page = page, datetime = "2020-01-01 00:00:00" },
        }
        readerui.annotation:sortItems(bookmarks)
        assert.are.equal("2020-01-01 00:00:00", bookmarks[1].datetime)
        assert.are.equal("2020-01-02 00:00:00", bookmarks[2].datetime)
    end)

end)
