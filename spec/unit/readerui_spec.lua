describe("Readerui module", function()
    local DocumentRegistry, ReaderUI, DocSettings, UIManager, Screen
    local sample_epub = "spec/front/unit/data/juliet.epub"
    local readerui
    setup(function()
        require("commonrequire")
        disable_plugins()
        DocumentRegistry = require("document/documentregistry")
        ReaderUI = require("apps/reader/readerui")
        DocSettings = require("docsettings")
        UIManager = require("ui/uimanager")
        Screen = require("device").screen

        readerui = ReaderUI:new{
            dimen = Screen:getSize(),
            document = DocumentRegistry:openDocument(sample_epub),
        }
    end)
    it("should save settings", function()
        -- remove history settings and sidecar settings
        DocSettings:open(sample_epub):purge()
        local doc_settings = DocSettings:open(sample_epub)
        assert.are.same(doc_settings.data, {doc_path = sample_epub})
        readerui:saveSettings()
        assert.are_not.same(readerui.doc_settings.data, {doc_path = sample_epub})
        doc_settings = DocSettings:open(sample_epub)
        assert.truthy(doc_settings.data.last_xpointer)
        assert.are.same(doc_settings.data.last_xpointer,
                readerui.doc_settings.data.last_xpointer)
    end)
    it("should show reader", function()
        UIManager:quit()
        UIManager:show(readerui)
        UIManager:scheduleIn(1, function()
            UIManager:close(readerui)
            -- We haven't torn it down yet
            ReaderUI.instance = readerui
        end)
        UIManager:run()
    end)
    it("should close document", function()
        readerui:closeDocument()
        assert(readerui.document == nil)
        readerui:onClose()
    end)
    it("should not reset ReaderUI.instance by mistake", function()
        ReaderUI:doShowReader(sample_epub) -- spins up a new, sane instance
        local new_readerui = ReaderUI.instance
        assert.is.truthy(new_readerui.document)
        -- This *will* trip:
        -- * A pair of ReaderUI instance mimsatch warnings (on open/close) because it bypasses the safety of doShowReader!
        -- * A refcount warning from DocumentRegistry, because bypassinf the safeties means that two different instances opened the same Document.
        ReaderUI:new{
            dimen = Screen:getSize(),
            document = DocumentRegistry:openDocument(sample_epub)
        }:onClose()
        assert.is.truthy(new_readerui.document)
        new_readerui:closeDocument()
        new_readerui:onClose()
    end)
    it("should not update last read dates when closing a frozen finished book", function()
        local ReadCollection = require("readcollection")
        local ReadHistory = require("readhistory")
        local file = require("ffi/util").realpath(sample_epub)
        local doc_settings = DocSettings:open(sample_epub)
        finally(function()
            ReadCollection:removeItem(file, "favorites")
            doc_settings:purge()
            G_reader_settings:delSetting("history_freeze_finished_books")
        end)
        doc_settings:saveSetting("summary", { status = "complete" })
        doc_settings:flush()
        G_reader_settings:makeTrue("history_freeze_finished_books")

        ReadCollection:addItem(file, "favorites")
        ReadCollection.coll.favorites[file].attr.access = 1
        ReadHistory.hist = { { time = 1, file = "other" } }
        ReaderUI:doShowReader(sample_epub)
        ReaderUI.instance:onClose()
        ReadHistory:reload(true)
        assert.is.same(1, ReadHistory.hist[1].time)
        assert.is.same(1, ReadCollection.coll.favorites[file].attr.access)

        ReadHistory.hist = {}
        ReaderUI:doShowReader(sample_epub)
        ReaderUI.instance:onClose()
        assert.is.same({}, ReadHistory.hist)
    end)
end)
