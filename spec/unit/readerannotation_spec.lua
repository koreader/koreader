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

describe("ReaderAnnotation highlights relocation", function()
    local DocSettings, DocumentRegistry, InfoMessage, ReaderAnnotation, ReaderUI, Screen, Trapper, UIManager, lfs
    local filepath, mod_time, readerui, messages, is_search_completed

    local intro = "<p>An introduction added to the book.</p>"
    local body = "<p>The first paragraph is short.</p>"
              .. "<p>The second one has some <b>bold</b> words in it.</p>"
              .. "<p>The third paragraph ends the book.</p>"

    setup(function()
        require("commonrequire")
        disable_plugins()
        DocSettings = require("docsettings")
        DocumentRegistry = require("document/documentregistry")
        InfoMessage = require("ui/widget/infomessage")
        ReaderAnnotation = require("apps/reader/modules/readerannotation")
        ReaderUI = require("apps/reader/readerui")
        Screen = require("device").screen
        Trapper = require("ui/trapper")
        UIManager = require("ui/uimanager")
        lfs = require("libs/libkoreader-lfs")
        filepath = require("datastorage"):getDataDir() .. "/readerannotation.html"
    end)

    local function write_book(html)
        local file = io.open(filepath, "w")
        file:write("<html><body>", html, "</body></html>")
        file:close()
        mod_time = mod_time + 60
        lfs.touch(filepath, mod_time, mod_time)
    end

    local function open_book()
        if readerui then
            readerui:onClose()
        end
        readerui = ReaderUI:new{
            dimen = Screen:getSize(),
            document = DocumentRegistry:openDocument(filepath),
        }
    end

    local function highlight_text(first_text, last_text, nth_match)
        local function find_text(text)
            return readerui.document:findAllText(text, false, 0, 10, false, 0x0001)[nth_match or 1]
        end
        local pos0 = find_text(first_text).start
        local pos1 = find_text(last_text or first_text)["end"]
        readerui.highlight.selected_text = {
            pos0 = pos0,
            pos1 = pos1,
            text = readerui.document:getTextFromXPointers(pos0, pos1),
        }
        return readerui.annotation.annotations[readerui.highlight:saveHighlight()]
    end

    local function get_highlighted_texts()
        local texts = {}
        for i, item in ipairs(readerui.annotation.annotations) do
            texts[i] = readerui.document:getTextFromXPointers(item.pos0, item.pos1)
        end
        return texts
    end

    local function assert_message(nb_relocated, nb_not_found)
        assert.are.equal(1, #messages)
        local text = "Highlights relocated: " .. nb_relocated .. "\nHighlights not found: " .. nb_not_found
        assert.truthy(messages[1]:find(text, 1, true))
    end

    before_each(function()
        messages = {}
        is_search_completed = true
        stub(Trapper, "wrap", function(_, func) func() end)
        stub(Trapper, "dismissableRunInSubprocess", function(_, task)
            if is_search_completed then
                return true, task()
            end
            return false
        end)
        stub(InfoMessage, "new", function(_, options) return options end)
        stub(UIManager, "show", function(_, message) table.insert(messages, message.text) end)
        mod_time = os.time() - 3600
        write_book(body)
        DocSettings:open(filepath):purge()
        open_book()
    end)

    after_each(function()
        readerui:onClose()
        readerui = nil
        Trapper.wrap:revert()
        Trapper.dismissableRunInSubprocess:revert()
        InfoMessage.new:revert()
        UIManager.show:revert()
        DocSettings:open(filepath):purge()
        os.remove(filepath)
    end)

    it("should leave highlights unchanged when the book file has not been modified", function()
        local item = highlight_text("has some bold words")
        local pos0, pos1 = item.pos0, item.pos1
        local relocate_highlights = spy.on(ReaderAnnotation, "relocateHighlights")
        open_book()
        relocate_highlights:revert()
        assert.spy(relocate_highlights).was_not_called()
        item = readerui.annotation.annotations[1]
        assert.are.equal(pos0, item.pos0)
        assert.are.equal(pos1, item.pos1)
        assert.are.same({}, messages)
    end)

    it("should not check highlights when only the modification time of the book file has changed", function()
        highlight_text("has some bold words")
        local previous_mod_time = readerui.document.mod_time
        write_book(body)
        local relocate_highlights = spy.on(ReaderAnnotation, "relocateHighlights")
        open_book()
        relocate_highlights:revert()
        assert.are_not.equal(previous_mod_time, readerui.document.mod_time)
        assert.spy(relocate_highlights).was_not_called()
    end)

    it("should not search for highlights still in place in a modified book", function()
        highlight_text("has some bold words")
        write_book(body .. "<p>An appendix added to the book.</p>")
        local find_relocated_highlights = spy.on(ReaderAnnotation, "findRelocatedHighlights")
        open_book()
        find_relocated_highlights:revert()
        assert.spy(find_relocated_highlights).was_not_called()
        assert.are.same({ "has some bold words" }, get_highlighted_texts())
        assert.are.same({}, messages)
        assert.are.equal(lfs.attributes(filepath, "size"), readerui.doc_settings:readSetting("doc_size"))
    end)

    it("should relocate a highlight when text has been added before it", function()
        local pos0 = highlight_text("has some bold words").pos0
        write_book(intro .. body)
        open_book()
        local item = readerui.annotation.annotations[1]
        assert.are_not.equal(pos0, item.pos0)
        assert.are.equal(item.pos0, item.page)
        assert.are.equal(readerui.document:getPageFromXPointer(item.pos0), item.pageno)
        assert.are.equal(readerui.document:getEPubCFIRangeFromXPointers(item.pos0, item.pos1), item.epubcfi)
        assert.are.same({ "has some bold words" }, get_highlighted_texts())
        assert_message(1, 0)
        assert.are.equal(lfs.attributes(filepath, "size"), readerui.doc_settings:readSetting("doc_size"))
    end)

    it("should relocate a highlight spanning multiple paragraphs", function()
        highlight_text("is short.", "The second one")
        write_book(intro .. body)
        open_book()
        assert.are.same({ "is short.\nThe second one" }, get_highlighted_texts())
    end)

    it("should keep highlights sorted by position", function()
        highlight_text("first paragraph")
        highlight_text("third paragraph")
        write_book("<p>The third paragraph begins the book.</p><p>The first paragraph is the last one.</p>")
        open_book()
        assert.are.same({ "third paragraph", "first paragraph" }, get_highlighted_texts())
    end)

    it("should leave a highlight alone when its text is not found exactly once", function()
        local lost = highlight_text("first paragraph")
        local ambiguous = highlight_text("third paragraph")
        local lost_pos0, ambiguous_pos0 = lost.pos0, ambiguous.pos0
        write_book(intro .. "<p>The third paragraph.</p><p>Another third paragraph.</p>")
        open_book()
        local annotations = readerui.annotation.annotations
        assert.are.equal(2, #annotations)
        assert.are.equal(lost_pos0, annotations[1].pos0)
        assert.are.equal(ambiguous_pos0, annotations[2].pos0)
        assert_message(0, 2)
    end)

    it("should report relocated and not found highlights", function()
        highlight_text("first paragraph")
        highlight_text("has some bold words")
        write_book(intro .. intro .. "<p>The second one has some <b>bold</b> words in it.</p>")
        open_book()
        assert_message(1, 1)
    end)

    it("should not relocate a highlight into another word", function()
        write_book("<p>Modern art is nice.</p><p>We went to the party.</p>")
        open_book()
        local pos0 = highlight_text("art").pos0
        write_book("<p>Modern painting is nice.</p><p>We went to the party.</p>")
        open_book()
        assert.are.equal(pos0, readerui.annotation.annotations[1].pos0)
        assert_message(0, 1)
    end)

    it("should relocate a highlight whose text is also found inside another word", function()
        local text = "<p>Modern art is nice.</p><p>We went to the party.</p>"
        write_book(text)
        open_book()
        highlight_text("art")
        write_book(intro .. text)
        open_book()
        assert.are.same({ "art" }, get_highlighted_texts())
        assert_message(1, 0)
    end)

    it("should relocate a highlight next to a line break or a footnote marker", function()
        local verse = "<p>Roses are red,<br/>«violets» are blue.</p><p>A bold claim<sup>12</sup> was made.<sup>13</sup></p>"
        write_book(verse)
        open_book()
        highlight_text("Roses are red,")
        highlight_text("«violets» are blue.")
        highlight_text("bold claim")
        highlight_text("was made.")
        write_book(intro .. verse)
        open_book()
        assert.are.same({ "Roses are red,", "«violets» are blue.", "bold claim", "was made." }, get_highlighted_texts())
    end)

    it("should not relocate a highlight when its text is also found next to a line break", function()
        local verse = "<p>So spoke the raven<br/>and left.</p><p>I saw the raven there.</p>"
        write_book(verse)
        open_book()
        local pos0 = highlight_text("the raven").pos0
        write_book(intro .. verse)
        open_book()
        assert.are.equal(pos0, readerui.annotation.annotations[1].pos0)
        assert_message(0, 1)
    end)

    it("should not relocate a highlight onto another highlight of the same text", function()
        write_book("<p>The third chapter.</p><p>Again the third chapter.</p>")
        open_book()
        local pos0 = highlight_text("third chapter").pos0
        highlight_text("third chapter", nil, 2)
        write_book("<p>The chapter.</p><p>Again the third chapter.</p>")
        open_book()
        assert.are.equal(pos0, readerui.annotation.annotations[1].pos0)
        assert.are.equal("third chapter", get_highlighted_texts()[2])
        assert_message(0, 1)
    end)

    it("should update the page number of a highlight still in place", function()
        local target = "<div><p>The page of this paragraph changes.</p></div>"
        write_book("<div><p>A short chapter.</p></div>" .. target)
        open_book()
        local item = highlight_text("this paragraph")
        local pos0, pageno = item.pos0, item.pageno
        write_book("<div>" .. string.rep("<p>A paragraph added to the chapter.</p>", 200) .. "</div>" .. target)
        open_book()
        item = readerui.annotation.annotations[1]
        assert.are.equal(pos0, item.pos0)
        assert.are_not.equal(pageno, item.pageno)
        assert.are.equal(readerui.document:getPageFromXPointer(item.pos0), item.pageno)
        assert.are.same({}, messages)
    end)

    it("should wait for a proposed DOM version upgrade", function()
        local pos0 = highlight_text("has some bold words").pos0
        local previous_size = lfs.attributes(filepath, "size")
        readerui.doc_settings:saveSetting("cre_dom_version", readerui.document:getOldestDomVersion())
        write_book(intro .. body)
        open_book()
        assert.are.equal(pos0, readerui.annotation.annotations[1].pos0)
        assert.are.equal(previous_size, readerui.doc_settings:readSetting("doc_size"))
    end)

    it("should leave a highlight alone when its text has been edited", function()
        local item = highlight_text("has some bold words")
        local pos0 = item.pos0
        item.text = "third paragraph"
        item.text_edited = true
        write_book(intro .. body)
        open_book()
        assert.are.equal(pos0, readerui.annotation.annotations[1].pos0)
        assert.are.same({}, messages)
    end)

    it("should try again at next opening when the search has been cancelled", function()
        local pos0 = highlight_text("has some bold words").pos0
        local previous_size = lfs.attributes(filepath, "size")
        write_book(intro .. body)
        is_search_completed = false
        open_book()
        assert.are.equal(pos0, readerui.annotation.annotations[1].pos0)
        assert.are.equal(previous_size, readerui.doc_settings:readSetting("doc_size"))
        is_search_completed = true
        open_book()
        assert.are.same({ "has some bold words" }, get_highlighted_texts())
    end)

    it("should check again at next opening when the book file has been modified during the search", function()
        highlight_text("has some bold words")
        write_book(intro .. body)
        local findRelocatedHighlights = ReaderAnnotation.findRelocatedHighlights
        stub(ReaderAnnotation, "findRelocatedHighlights", function(...)
            write_book(intro .. intro .. body)
            return findRelocatedHighlights(...)
        end)
        open_book()
        ReaderAnnotation.findRelocatedHighlights:revert()
        open_book()
        assert.are.same({ "has some bold words" }, get_highlighted_texts())
    end)

end)
