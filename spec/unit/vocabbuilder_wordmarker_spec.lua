describe("Vocabulary builder word marker", function()
    local Blitbuffer, DB, DocSettings, DocumentRegistry, Event, Geom, ReaderUI, Screen, UIManager, WordMarker
    local old_package_path, html_file
    local readerui, marker, enabled

    local HTML = [[<html><body>
<p>The keeper was a melancholy man. Melancholy tunes drifted past the keepers, and he kept a meti&#173;culous record.</p>
<p>बच्चे की जिज्ञासा देखकर दादी मुस्कुराईं। ছেলেটির কৌতূহল দেখে ঠাকুমা হাসলেন।</p>
<p>He said it wasn't (ephemeral), but &#8220;ephemeral&#8221;.</p>
%s
<h1 style="page-break-before: always">Second</h1><p>An obstinate lighthouse.</p>
</body></html>]]

    local function addWord(word, highlight)
        DB:insertOrUpdate{ book_title = "Test", time = os.time(), word = word, highlight = highlight }
    end

    -- Returns the text below each marked box, to check that the right words are marked
    local function markedWords()
        marker:update()
        local words = {}
        for _, box in ipairs(marker.boxes) do
            local wordbox = readerui.document:getWordFromPosition(
                { x = box.x + math.floor(box.w / 2), y = box.y + math.floor(box.h / 2) }, true)
            table.insert(words, wordbox and wordbox.word or "?")
        end
        return words
    end

    local function openBook(extra)
        local f = io.open(html_file, "w")
        f:write((HTML:gsub("%%s", extra or "")))
        f:close()
        readerui = ReaderUI:new{
            dimen = Screen:getSize(),
            document = DocumentRegistry:openDocument(html_file),
        }
        marker = WordMarker:new{
            ui = readerui,
            is_enabled_func = function() return enabled end,
        }
    end

    setup(function()
        require("commonrequire")
        disable_plugins()
        old_package_path = package.path
        package.path = "plugins/vocabbuilder.koplugin/?.lua;" .. package.path
        Blitbuffer = require("ffi/blitbuffer")
        DocSettings = require("docsettings")
        DocumentRegistry = require("document/documentregistry")
        Event = require("ui/event")
        Geom = require("ui/geometry")
        ReaderUI = require("apps/reader/readerui")
        Screen = require("device").screen
        UIManager = require("ui/uimanager")
        DB = require("db")
        WordMarker = require("wordmarker")
        html_file = require("datastorage"):getDataDir() .. "/wordmarker_test.html"
    end)

    teardown(function()
        package.path = old_package_path
        package.unload("db")
        package.unload("wordmarker")
        os.remove(html_file)
    end)

    before_each(function()
        enabled = true
        DB:purge()
    end)

    after_each(function()
        if readerui then
            if marker then marker:stop() end
            readerui:closeDocument()
            readerui:onClose()
            readerui = nil
            DocSettings:open(html_file):purge() -- don't reopen the next one on the same page
        end
        DB:purge()
    end)

    describe("database", function()
        it("should list the saved words and the form they were saved from", function()
            addWord("run", "running")
            addWord("keeper")
            local words = DB:selectAllWords()
            table.sort(words)
            assert.are.same({ "keeper", "run", "running" }, words)
        end)

        it("should return an empty list when there are no words", function()
            assert.are.same({}, DB:selectAllWords())
        end)

        it("should change revision whenever the word list changes", function()
            local revision = DB.revision
            addWord("keeper")
            assert.is_true(DB.revision > revision)
            revision = DB.revision
            DB:remove{ word = "keeper" }
            assert.is_true(DB.revision > revision)
            revision = DB.revision
            DB:purge()
            assert.is_true(DB.revision > revision)
        end)
    end)

    describe("finding words", function()
        it("should mark whole words in any case", function()
            addWord("melancholy")
            addWord("keeper")
            openBook()
            assert.are.same({ "keeper", "melancholy", "Melancholy" }, markedWords())
        end)

        it("should mark the form a word was saved from", function()
            addWord("drift", "drifted")
            openBook()
            assert.are.same({ "drifted" }, markedWords())
        end)

        it("should mark Hindi and Bengali words", function()
            addWord("जिज्ञासा")
            addWord("কৌতূহল")
            openBook()
            assert.are.same({ "जिज्ञासा", "কৌতূহল" }, markedWords())
        end)

        it("should mark words next to punctuation", function()
            addWord("ephemeral")
            openBook()
            assert.are.same(2, #markedWords())
        end)

        it("should mark words containing soft hyphens", function()
            addWord("meticulous")
            openBook()
            assert.is_true(#markedWords() > 0)
        end)

        it("should only mark words on the current page", function()
            addWord("obstinate")
            openBook()
            assert.are.same({}, markedWords())
            readerui:handleEvent(Event:new("GotoPage", 2))
            assert.are.same({ "obstinate" }, markedWords())
        end)

        it("should mark nothing when there are no saved words", function()
            openBook()
            assert.are.same({}, markedWords())
        end)

        it("should leave the engine's own highlight alone", function()
            addWord("melancholy")
            openBook()
            local doc = readerui.document
            local size = Screen:getSize()
            local function render()
                doc:resetBufferCache()
                local bb = Blitbuffer.new(size.w, size.h, Blitbuffer.TYPE_BB8)
                doc:drawCurrentViewByPage(bb, 0, 0, size, 1)
                local content = require("ffi").string(bb.data, bb.stride * bb.h)
                bb:free()
                return content
            end
            local plain = render()
            local first_word_end = doc:getNextVisibleWordEnd(doc:getXPointer())
            doc:getTextFromXPointers(doc:getXPointer(), first_word_end, true)
            local highlighted = render()
            assert.is_false(plain == highlighted)
            marker:update()
            assert.are.same(2, #marker.boxes)
            assert.is_true(highlighted == render())
        end)
    end)

    describe("drawing", function()
        local function hasMark(bb, box)
            for x = box.x, box.x + box.w - 1 do
                for y = box.y, box.y + box.h - 1 do
                    if bb:getPixel(x, y):getColor8().a ~= 0xFF then return true end
                end
            end
            return false
        end

        local function paint()
            local size = Screen:getSize()
            local bb = Blitbuffer.new(size.w, size.h, Blitbuffer.TYPE_BB8)
            bb:fill(Blitbuffer.COLOR_WHITE)
            marker:paintTo(bb, 0, 0)
            return bb
        end

        it("should look for words after the page is shown, then draw them", function()
            addWord("melancholy")
            openBook()
            local schedule = spy.on(UIManager, "scheduleIn")
            paint():free()
            assert.spy(schedule).was.called(1)
            schedule:revert()
            assert.are.same(0, #marker.boxes)
            marker:update()
            local bb = paint()
            assert.are.same(2, #marker.boxes)
            assert.is_true(hasMark(bb, marker.boxes[1]))
            bb:free()
        end)

        it("should not look for words again when nothing changed", function()
            addWord("melancholy")
            openBook()
            marker:update()
            local schedule = spy.on(UIManager, "scheduleIn")
            paint():free()
            assert.spy(schedule).was_not.called()
            schedule:revert()
        end)

        it("should drop the marks of the previous page", function()
            addWord("melancholy")
            openBook()
            marker:update()
            readerui:handleEvent(Event:new("GotoPage", 2))
            paint():free()
            assert.are.same(0, #marker.boxes)
        end)

        it("should follow words being added and removed", function()
            openBook()
            marker:update()
            addWord("keeper")
            local schedule = spy.on(UIManager, "scheduleIn")
            paint():free()
            assert.spy(schedule).was.called(1)
            schedule:revert()
            assert.are.same({ "keeper" }, markedWords())
            DB:remove{ word = "keeper" }
            paint():free()
            assert.are.same({}, markedWords())
        end)

        it("should look for words again when the layout changes on the same page", function()
            -- "DocumentRerendered" is not sent when the rerendering is delayed
            addWord("melancholy")
            openBook()
            marker:update()
            assert.are.same(2, #marker.boxes)
            readerui.document:setFontSize(readerui.document:getFontSize() + 10)
            paint():free()
            assert.are.same(0, #marker.boxes)
        end)

        it("should look for words again when the view mode changes", function()
            addWord("melancholy")
            openBook()
            marker:update()
            readerui:handleEvent(Event:new("SetViewMode", "scroll"))
            paint():free()
            assert.are.same(0, #marker.boxes)
        end)

        it("should not draw over the status bar", function()
            openBook()
            marker:update()
            local size = Screen:getSize()
            local footer_height = readerui.view.footer:getHeight()
            assert.is_true(footer_height > 0)
            readerui.view.footer_visible = true
            local box = Geom:new{ x = 0, y = 0, w = Screen:scaleBySize(50), h = Screen:scaleBySize(20) }
            box.y = size.h - box.h
            marker.boxes = { box }
            local bb = paint()
            assert.is_false(hasMark(bb, box))
            bb:free()
            box.y = size.h - footer_height - 2 * box.h
            bb = paint()
            assert.is_true(hasMark(bb, box))
            bb:free()
        end)

        it("should do nothing when disabled", function()
            addWord("melancholy")
            openBook()
            marker:update()
            enabled = false
            local schedule = spy.on(UIManager, "scheduleIn")
            local bb = paint()
            assert.spy(schedule).was_not.called()
            schedule:revert()
            assert.are.same(0, #marker.boxes)
            bb:free()
        end)

        it("should not run after the book is closed", function()
            addWord("melancholy")
            openBook()
            paint():free()
            marker:stop()
            local unscheduled = UIManager:unschedule(marker.update_func)
            assert.is_falsy(unscheduled)
        end)
    end)

    describe("plugin", function()
        local function openWithPlugin(file)
            readerui = ReaderUI:new{
                dimen = Screen:getSize(),
                document = DocumentRegistry:openDocument(file),
            }
            marker = readerui.view.view_modules.word_marker
        end

        setup(function()
            load_plugin("vocabbuilder.koplugin")
        end)

        teardown(function()
            disable_plugins()
        end)

        it("should be off by default, and follow its setting", function()
            addWord("melancholy")
            openBook()
            marker = readerui.view.view_modules.word_marker
            assert.is_truthy(marker)
            assert.is_falsy(marker.is_enabled_func())
            G_reader_settings:readSetting("vocabulary_builder").mark_words = true
            assert.is_true(marker.is_enabled_func())
            G_reader_settings:readSetting("vocabulary_builder").mark_words = nil
        end)

        it("should mark the pages shown, and only them, with two pages side by side", function()
            addWord("the")
            Screen:setRotationMode(Screen.DEVICE_ROTATED_CLOCKWISE)
            openWithPlugin("spec/front/unit/data/juliet.epub")
            local doc = readerui.document
            readerui:handleEvent(Event:new("SetVisiblePages", 2))
            assert.are.same(2, doc:getVisiblePageCount())
            for _, part in ipairs{ 0.25, 0.75 } do
                readerui:handleEvent(Event:new("GotoPage", math.floor(doc:getPageCount() * part)))
                local words = spy.on(doc, "getNextVisibleWordEnd")
                marker:update()
                assert.is_true(#marker.boxes > 0)
                assert.is_true(#words.calls < 1500)
                words:revert()
            end
            Screen:setRotationMode(Screen.DEVICE_ROTATED_UPRIGHT)
        end)

        it("should stop when the book is closed", function()
            openWithPlugin("spec/front/unit/data/juliet.epub")
            -- The vocabulary builder uses the array part of the plugin for its own widgets
            local plugin
            for _, module in ipairs(readerui) do
                if module.onShowVocabBuilder then plugin = module end
            end
            plugin:onShowVocabBuilder()
            plugin.widget:onClose()
            marker:update()
            assert.is_truthy(marker.shown_state)
            readerui:handleEvent(Event:new("CloseDocument"))
            assert.is_nil(marker.shown_state)
        end)

        it("should not be used with fixed layout documents", function()
            openWithPlugin("spec/front/unit/data/sample.pdf")
            assert.is_nil(marker)
        end)
    end)
end)
