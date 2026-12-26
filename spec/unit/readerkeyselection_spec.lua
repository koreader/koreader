describe("ReaderKeySelection module", function()
    local Device, DocumentRegistry, Event, ReaderUI, Screen, UIManager

    setup(function()
        require("commonrequire")
        disable_plugins()
        Device = require("device")
        require("document/canvascontext"):init(Device)
        DocumentRegistry = require("document/documentregistry")
        Event = require("ui/event")
        ReaderUI = require("apps/reader/readerui")
        Screen = Device.screen
        UIManager = require("ui/uimanager")
    end)

    describe("line lookup", function()
        local ReaderKeySelection

        setup(function()
            ReaderKeySelection = require("apps/reader/modules/readerkeyselection")
        end)

        local function getLines(rects)
            local lines = {}
            for i, r in ipairs(rects) do
                lines[i] = { rect = { x = r[1], y = r[2], w = r[3], h = 10 } }
            end
            return lines
        end

        local function getAdjacent(lines, line_idx, dy, anchor_x)
            return ReaderKeySelection:_getPagingAdjacentLine(lines, line_idx, dy, 0, anchor_x)
        end

        it("should stay in the current column", function()
            local lines = getLines{
                { 0, 0, 210 }, -- title
                { 0, 20, 100 }, { 0, 40, 30 }, { 0, 60, 100 }, -- left column
                { 110, 17, 100 }, { 110, 37, 100 }, { 110, 57, 100 }, -- right column
            }
            assert.are.equal(3, getAdjacent(lines, 2, 1, 80))
            assert.are.equal(4, getAdjacent(lines, 3, 1, 80))
            assert.are.equal(3, getAdjacent(lines, 4, -1, 80))
            assert.are.equal(6, getAdjacent(lines, 5, 1, 150))
            assert.are.equal(1, getAdjacent(lines, 5, -1, 150))
            -- from the title, go to the column we are above of
            assert.are.equal(2, getAdjacent(lines, 1, 1, 50))
            assert.are.equal(5, getAdjacent(lines, 1, 1, 150))
            assert.is_nil(getAdjacent(lines, 1, -1, 50))
        end)

        it("should not skip a centered line after a short one", function()
            local lines = getLines{ { 0, 0, 200 }, { 0, 20, 30 }, { 80, 40, 40 }, { 0, 60, 200 } }
            assert.are.equal(3, getAdjacent(lines, 2, 1, 10))
            assert.are.equal(4, getAdjacent(lines, 3, 1, 10))
            assert.are.equal(3, getAdjacent(lines, 4, -1, 10))
        end)
    end)

    describe("word by word selection in PDF documents", function()
        local readerui, keyselection
        local orig_hasDPad

        setup(function()
            readerui = ReaderUI:new{
                dimen = Screen:getSize(),
                document = DocumentRegistry:openDocument("spec/front/unit/data/paper.pdf"),
                _testsuite = true,
            }
            readerui.hinting.view.hinting = false
            readerui:handleEvent(Event:new("SetScrollMode", false))
            readerui.document.configurable.text_wrap = 0
            readerui.paging:onGotoPage(2)
            keyselection = readerui.keyselection
        end)
        teardown(function()
            readerui:onClose()
        end)
        before_each(function()
            G_reader_settings:delSetting("highlight_non_touch_snap_to_words")
            orig_hasDPad = Device.hasDPad
            Device.hasDPad = function() return true end
            keyselection._previous_indicator_pos = nil
            UIManager:quit()
            UIManager:show(readerui)
            keyselection:startHighlightIndicator()
        end)
        after_each(function()
            keyselection:stopHighlightIndicator(true)
            readerui.highlight:clear()
            Device.hasDPad = orig_hasDPad
        end)

        local function current()
            local lines = keyselection:_getPagingLines()
            local line_idx, word_idx = keyselection:_getPagingWordAtRect(lines, keyselection._current_indicator_pos)
            return line_idx, word_idx, lines
        end

        it("should start on a word", function()
            local line_idx, word_idx, lines = current()
            local word = lines[line_idx].words[word_idx]
            local rect = keyselection._current_indicator_pos
            assert.is.near(word.x, rect.x + rect.w / 2, 0.01)
            assert.is.near(word.y, rect.y + rect.h / 2, 0.01)
        end)

        it("should go through all words with Right, and back with Left", function()
            local line_idx, word_idx, lines = current()
            local start_line_idx, start_word_idx = line_idx, word_idx
            local moves = 40
            for _ = 1, moves do
                if word_idx < #lines[line_idx].words then
                    word_idx = word_idx + 1
                else
                    line_idx, word_idx = line_idx + 1, 1
                end
                keyselection:moveHighlightIndicator({1, 0})
                local l, w = current()
                assert.are.same({ line_idx, word_idx }, { l, w })
            end
            for _ = 1, moves do
                keyselection:moveHighlightIndicator({-1, 0})
            end
            local l, w = current()
            assert.are.same({ start_line_idx, start_word_idx }, { l, w })
        end)

        it("should move line by line, staying in the column", function()
            local line_idx, _, lines = current()
            for _ = 1, 5 do
                local prev = lines[line_idx].rect
                keyselection:moveHighlightIndicator({0, 1})
                line_idx = current()
                local rect = lines[line_idx].rect
                assert.is_true(rect.y > prev.y)
                assert.is_true(rect.x < prev.x + prev.w and prev.x < rect.x + rect.w)
                -- no line of this column was skipped
                for _, line in ipairs(lines) do
                    local r = line.rect
                    if r.x < prev.x + prev.w and prev.x < r.x + r.w then
                        assert.is_false(r.y > prev.y + prev.h / 2 and r.y + r.h / 2 < rect.y)
                    end
                end
            end
        end)

        it("should extend the selection by whole lines", function()
            keyselection:highlightPress(true)
            assert.are.equal(1, #readerui.highlight.selected_text.sboxes)
            keyselection:moveHighlightIndicator({0, 1})
            assert.are.equal(2, #readerui.highlight.selected_text.sboxes)
            keyselection:moveHighlightIndicator({0, 1})
            assert.are.equal(3, #readerui.highlight.selected_text.sboxes)
            keyselection:moveHighlightIndicator({0, -1})
            assert.are.equal(2, #readerui.highlight.selected_text.sboxes)
        end)

        it("should put the I-beam before the word, or after it at the end of the selection", function()
            local function checkIBeam(is_after)
                local line_idx, word_idx, lines = current()
                local word = lines[line_idx].words[word_idx]
                local overlay = keyselection._indicator_overlay
                assert.is_true(overlay.is_ibeam)
                local ibeam_x = overlay.indicator_rect.x + overlay.indicator_rect.w / 2
                if is_after then
                    assert.is_true(ibeam_x >= word.x1)
                else
                    assert.is_true(ibeam_x <= word.x0)
                end
            end
            checkIBeam(false)
            keyselection:moveHighlightIndicator({0, 1})
            checkIBeam(false)
            keyselection:highlightPress(true)
            checkIBeam(true)
            keyselection:moveHighlightIndicator({1, 0})
            checkIBeam(true)
            keyselection:moveHighlightIndicator({0, 1})
            checkIBeam(true)
            keyselection:moveHighlightIndicator({0, -1})
            keyselection:moveHighlightIndicator({0, -1})
            checkIBeam(false)
        end)

        it("should unselect the first word when going back before it", function()
            local highlight = readerui.highlight
            local function text() return highlight.selected_text and highlight.selected_text.text end
            -- go to the middle of a line
            local line_idx, word_idx, lines = current()
            while word_idx < 3 or word_idx > #lines[line_idx].words - 2 do
                keyselection:moveHighlightIndicator({1, 0})
                line_idx, word_idx = current()
            end
            keyselection:highlightPress(true)
            local first = text()
            keyselection:moveHighlightIndicator({1, 0})
            assert.are.equal(first .. " ", text():sub(1, #first + 1))
            keyselection:moveHighlightIndicator({-1, 0})
            assert.are.equal(first, text())
            keyselection:moveHighlightIndicator({-1, 0})
            assert.is_nil(text())
            keyselection:moveHighlightIndicator({-1, 0})
            local previous = text()
            assert.is_nil(previous:find(" "))
            local l, w = current()
            assert.are.same({ line_idx, word_idx - 1 }, { l, w })
            keyselection:moveHighlightIndicator({-1, 0})
            assert.are.equal(" " .. previous, text():sub(-#previous - 1))
            keyselection:moveHighlightIndicator({1, 0})
            assert.are.equal(previous, text())
            keyselection:moveHighlightIndicator({1, 0})
            assert.is_nil(text())
            keyselection:moveHighlightIndicator({1, 0})
            assert.are.equal(first, text())
            -- the first word is not included when going up either
            keyselection:moveHighlightIndicator({0, -1})
            assert.are.equal(" " .. previous, text():sub(-#previous - 1))
            keyselection:moveHighlightIndicator({0, 1})
            assert.are.equal(first, text())
            -- nothing selected: just leave
            keyselection:moveHighlightIndicator({-1, 0})
            keyselection:highlightPress()
            assert.is_false(keyselection:isActive())
            assert.is_nil(highlight.hold_pos)
        end)

        it("should follow text in reflow and scroll modes", function()
            for _, mode in ipairs{ "reflow", "scroll" } do
                keyselection:stopHighlightIndicator(true)
                if mode == "reflow" then
                    readerui.document.configurable.text_wrap = 1
                    readerui:handleEvent(Event:new("ReflowUpdated"))
                else
                    readerui:handleEvent(Event:new("SetScrollMode", true))
                end
                UIManager:forceRePaint()
                keyselection:startHighlightIndicator()
                keyselection:highlightPress(true)
                keyselection:moveHighlightIndicator({0, 1})
                assert.are.equal(2, #readerui.highlight.selected_text.sboxes)
                keyselection:stopHighlightIndicator(true)
                if mode == "reflow" then
                    readerui.document.configurable.text_wrap = 0
                    readerui:handleEvent(Event:new("ReflowUpdated"))
                else
                    readerui:handleEvent(Event:new("SetScrollMode", false))
                end
                UIManager:forceRePaint()
            end
        end)

        it("should move freely when disabled", function()
            G_reader_settings:makeFalse("highlight_non_touch_snap_to_words")
            local rect = keyselection._current_indicator_pos
            keyselection:moveHighlightIndicator({0, 1})
            assert.are.equal(rect.x, keyselection._current_indicator_pos.x)
            assert.is_true(keyselection._current_indicator_pos.y > rect.y)
            assert.is_false(keyselection._indicator_overlay.is_ibeam)
        end)

        it("should move by words on any device with a D-pad", function()
            local orig_isTouchDevice = Device.isTouchDevice
            for _, is_touch in ipairs{ true, false } do
                Device.isTouchDevice = function() return is_touch end
                assert.is_true(keyselection:snapToWordsActive())
            end
            Device.isTouchDevice = orig_isTouchDevice
            Device.hasDPad = function() return false end
            assert.is_false(keyselection:snapToWordsActive())
        end)

        it("should only look for lines again when the view changes", function()
            local lines = keyselection:_getPagingLines()
            keyselection:moveHighlightIndicator({0, 1})
            keyselection:highlightPress(true)
            keyselection:moveHighlightIndicator({1, 0})
            assert.is_true(lines == keyselection:_getPagingLines())
            keyselection:stopHighlightIndicator(true)
            assert.is_nil(keyselection._paging_lines)

            keyselection:startHighlightIndicator()
            lines = keyselection:_getPagingLines()
            readerui.paging:onGotoPage(3)
            local new_lines = keyselection:_getPagingLines()
            assert.is_false(lines == new_lines)
            assert.are.equal(3, new_lines[1].page)
            local old_x = new_lines[1].words[1].x
            local offset = readerui.view.state.offset
            offset.x = offset.x + 5
            assert.is.near(old_x + 5, keyselection:_getPagingLines()[1].words[1].x, 0.01)
            offset.x = offset.x - 5
            keyselection:stopHighlightIndicator(true)
            readerui.paging:onGotoPage(2)
        end)

        it("should only refresh where the I-beam was and is", function()
            local overlay = keyselection._indicator_overlay
            local old = overlay.indicator_rect
            local regions = {}
            local orig_setDirty = UIManager.setDirty
            UIManager.setDirty = function(_, widget, mode, region)
                if widget == overlay then
                    table.insert(regions, region)
                end
            end
            keyselection:moveHighlightIndicator({0, 1})
            UIManager.setDirty = orig_setDirty
            assert.are.equal(2, #regions)
            assert.is_true(regions[1]:contains(old))
            assert.is_true(regions[2]:contains(overlay.indicator_rect))
            assert.is_true(regions[1].w < 2 * old.w + 20 and regions[2].w < 2 * old.w + 20)
        end)
    end)

    it("should remove the indicator when the document is closed", function()
        local orig_hasDPad = Device.hasDPad
        Device.hasDPad = function() return true end
        for _, is_selecting in ipairs{ false, true } do
            UIManager:quit()
            local readerui = ReaderUI:new{
                dimen = Screen:getSize(),
                document = DocumentRegistry:openDocument("spec/front/unit/data/paper.pdf"),
                _testsuite = true,
            }
            UIManager:show(readerui)
            local keyselection = readerui.keyselection
            keyselection:startHighlightIndicator()
            if is_selecting then
                keyselection:highlightPress(true)
            end
            local overlay = keyselection._indicator_overlay
            assert.is_true(UIManager:isWidgetShown(overlay))
            readerui:onClose()
            assert.is_falsy(UIManager:isWidgetShown(overlay))
            assert.is_false(keyselection:isActive())
            assert.is_false(keyselection:highlightPress())
        end
        UIManager:quit()
        Device.hasDPad = orig_hasDPad
    end)
end)
