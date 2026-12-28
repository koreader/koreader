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

    describe("selection in EPUB documents", function()
        local readerui, keyselection, highlight
        local orig = {}

        setup(function()
            readerui = ReaderUI:new{
                dimen = Screen:getSize(),
                document = DocumentRegistry:openDocument("spec/front/unit/data/juliet.epub"),
                _testsuite = true,
            }
            keyselection = readerui.keyselection
            highlight = readerui.highlight
        end)
        teardown(function()
            readerui:onClose()
        end)
        before_each(function()
            for _, name in ipairs{ "hasDPad", "isTouchDevice", "useDPadAsActionKeys" } do
                orig[name] = Device[name]
            end
            Device.hasDPad = function() return true end
            Device.isTouchDevice = function() return false end
            Device.useDPadAsActionKeys = function() return true end
            UIManager:quit()
            UIManager:show(readerui)
            G_reader_settings:makeTrue("highlight_non_touch_ibeam")
            readerui.rolling:onGotoPage(20)
            keyselection._previous_indicator_pos = nil
            keyselection:startHighlightIndicator()
        end)
        after_each(function()
            keyselection:stopHighlightIndicator(true)
            highlight:clear()
            for name, func in pairs(orig) do
                Device[name] = func
            end
            G_reader_settings:delSetting("highlight_non_touch_dict_mode")
            G_reader_settings:delSetting("highlight_non_touch_ibeam")
        end)

        local function move(dx, dy, quick_move)
            keyselection:moveHighlightIndicator({ dx, dy, quick_move })
            return keyselection._previous_indicator_word
        end

        local function centerY()
            local rect = keyselection._current_indicator_pos
            return rect.y + rect.h / 2
        end

        -- Whether the I-beam is after the current word, or before it.
        local function isAfterWord()
            local overlay = keyselection._indicator_overlay
            assert.is_true(overlay.is_ibeam)
            local word = keyselection._previous_indicator_word
            local box = word.sbox
            if word.is_split_fragment then
                box = word.segments[word.is_split_fragment == "head" and 1 or #word.segments]
            end
            local x = overlay.indicator_rect.x + overlay.indicator_rect.w / 2
            assert.is_true(x <= box.x or x >= box.x + box.w)
            return x >= box.x + box.w
        end

        it("should start on a word", function()
            assert.is_true(keyselection:isActive())
            assert.is_truthy(keyselection._previous_indicator_word.word)
            assert.is_false(isAfterWord())
            -- already started
            assert.is_false(keyselection:startHighlightIndicator())
        end)

        it("should follow the text with Right, and come back with Left", function()
            local document = readerui.document
            local start_xp = keyselection._previous_indicator_word.pos0
            local xp = start_xp
            local moves = 0
            for _ = 1, 15 do
                local old_rect = keyselection._current_indicator_pos
                local word = move(1, 0)
                local rect = keyselection._current_indicator_pos
                if rect.x ~= old_rect.x or rect.y ~= old_rect.y then -- not at the end of the page
                    moves = moves + 1
                end
                if word.pos0 ~= xp then -- may be the other half of an hyphenated word
                    assert.are.equal(document:getNextVisibleWordStart(xp), word.pos0)
                    xp = word.pos0
                end
            end
            assert.is_true(moves > 5)
            for _ = 1, moves do
                move(-1, 0)
            end
            assert.are.equal(start_xp, keyselection._previous_indicator_word.pos0)
        end)

        it("should move line by line with Down and Up", function()
            local start_y = centerY()
            local y = start_y
            for _ = 1, 3 do
                move(0, 1)
                assert.is_true(centerY() > y)
                y = centerY()
            end
            for _ = 1, 3 do
                move(0, -1)
                assert.is_true(centerY() < y)
                y = centerY()
            end
            assert.are.equal(start_y, y)
        end)

        it("should move further with quick moves", function()
            local start_y = centerY()
            move(0, 1)
            local line_height = centerY() - start_y
            move(0, -1)
            move(0, 1, true)
            assert.is_true(centerY() - start_y > 2 * line_height)
        end)

        it("should stop at the end of the page", function()
            for _ = 1, 100 do
                move(0, 1)
            end
            local word = keyselection._previous_indicator_word
            assert.are.equal(1, keyselection._edge_dy)
            assert.are.equal(word, move(0, 1))
            assert.is_true(readerui.document:isXPointerInCurrentPage(word.pos0))
            -- other directions are not blocked
            move(0, -1)
            assert.are_not.equal(word.pos0, keyselection._previous_indicator_word.pos0)
        end)

        it("should extend the selection", function()
            keyselection:highlightPress(true)
            local first = highlight.selected_text.text
            move(1, 0)
            move(1, 0)
            local text = highlight.selected_text.text
            assert.are.equal(first, text:sub(1, #first))
            assert.is_true(#text > #first)
            keyselection:highlightPress()
            assert.is_false(keyselection:isActive())
            assert.is_nil(keyselection._indicator_overlay)
        end)

        it("should show crosshairs by default, and keep the first word selected when going back", function()
            keyselection:stopHighlightIndicator()
            G_reader_settings:delSetting("highlight_non_touch_ibeam")
            keyselection:startHighlightIndicator()
            local overlay = keyselection._indicator_overlay
            assert.is_false(overlay.is_ibeam)
            keyselection:highlightPress(true)
            local first = highlight.selected_text.text
            local length = #first
            for _, args in ipairs{ {-1, 0}, {-1, 0}, {0, -1} } do
                move(unpack(args))
                local text = highlight.selected_text.text
                assert.are.equal(first, text:sub(-#first))
                assert.is_true(#text > length)
                length = #text
            end
            assert.is_false(overlay.is_ibeam)
            assert.are.same(keyselection._current_indicator_pos, overlay.indicator_rect)
        end)

        it("should unselect the first word when going back before it", function()
            local function text()
                return highlight.selected_text and highlight.selected_text.text
            end
            keyselection:highlightPress(true)
            local first = text()
            assert.is_true(isAfterWord())
            move(1, 0)
            assert.are.equal(first, text():sub(1, #first))
            assert.is_true(isAfterWord())
            move(-1, 0)
            assert.is_nil(text():find(" "))
            assert.is_true(isAfterWord())
            move(-1, 0)
            assert.is_nil(text())
            assert.is_false(isAfterWord())
            move(-1, 0)
            local previous = text()
            assert.is_truthy(previous)
            assert.is_nil(previous:find(first, 1, true))
            assert.is_false(isAfterWord())
            move(-1, 0)
            assert.are.equal(previous, text():sub(-#previous))
            assert.is_true(#text() > #previous)
            move(1, 0)
            assert.are.equal(previous, text())
            move(1, 0)
            assert.is_nil(text())
            move(1, 0)
            assert.is_truthy(text():find(first:gsub("%p", ""), 1, true))
            -- not included when going up either
            move(0, -1)
            assert.are.equal(previous, text():sub(-#previous))
            move(0, 1)
            move(-1, 0)
            move(-1, 0)
        end)

        it("should do nothing when stopping with nothing selected", function()
            keyselection:highlightPress(true)
            move(-1, 0)
            assert.is_nil(highlight.selected_text)
            keyselection:highlightPress()
            assert.is_false(keyselection:isActive())
            assert.is_nil(highlight.hold_pos)
        end)

        it("should go over hyphenated words at once", function()
            local document = readerui.document
            local nb_split = 0
            for page = 20, 40 do
                keyselection:stopHighlightIndicator(true)
                readerui.rolling:onGotoPage(page)
                keyselection._previous_indicator_pos = nil
                keyselection:startHighlightIndicator()
                for _ = 1, 40 do
                    local xp = keyselection._previous_indicator_word.pos0
                    local word = move(1, 0)
                    if keyselection._edge_dx then break end
                    assert.are.equal(document:getNextVisibleWordStart(xp), word.pos0)
                    if keyselection:_isSplitHyphenatedWord(word) then
                        nb_split = nb_split + 1
                        assert.are.equal("head", word.is_split_fragment)
                        assert.is_false(isAfterWord())
                        keyselection:highlightPress(true)
                        assert.are.equal("tail", word.is_split_fragment)
                        assert.is_true(isAfterWord())
                        move(-1, 0)
                        assert.are.equal("head", word.is_split_fragment)
                        assert.is_nil(highlight.selected_text)
                        keyselection:stopHighlightIndicator(true)
                        break
                    end
                end
                if not keyselection:isActive() then
                    keyselection:startHighlightIndicator()
                end
            end
            assert.is_true(nb_split > 0)
        end)

        it("should not get stuck on hyphenated words when moving by lines", function()
            for page = 20, 40 do
                for _, dy in ipairs{ 1, -1 } do
                    for _, is_selecting in ipairs{ false, true } do
                        keyselection:stopHighlightIndicator(true)
                        readerui.rolling:onGotoPage(page)
                        keyselection._previous_indicator_pos = nil
                        keyselection:startHighlightIndicator()
                        if is_selecting then
                            keyselection:highlightPress(true)
                        end
                        local y = centerY()
                        for _ = 1, 60 do
                            move(0, dy)
                            if keyselection._edge_dy then break end
                            assert.is_true((centerY() - y) * dy > 0)
                            y = centerY()
                        end
                        assert.are.equal(dy, keyselection._edge_dy)
                    end
                end
            end
        end)

        it("should clear the selection when stopped with Back", function()
            keyselection:highlightPress(true)
            assert.is_truthy(highlight.selected_text)
            keyselection:onStopHighlightIndicator(true)
            assert.is_false(keyselection:isActive())
            assert.is_nil(highlight.selected_text)
            -- let Back do something else when there is nothing to stop
            assert.is_false(keyselection:onStopHighlightIndicator(true))
        end)

        it("should start again where it was stopped", function()
            move(0, 1)
            local word = move(1, 0)
            keyselection:stopHighlightIndicator()
            keyselection:startHighlightIndicator()
            assert.are.equal(word.pos0, keyselection._previous_indicator_word.pos0)
        end)

        it("should ignore keys when not active", function()
            keyselection:stopHighlightIndicator()
            assert.is_false(keyselection:moveHighlightIndicator({ 1, 0 }))
            assert.is_false(keyselection:highlightPress())
            assert.is_false(keyselection:highlightModifierPress())
        end)

        it("should start with Up or Down, then move", function()
            keyselection:stopHighlightIndicator()
            assert.is_true(keyselection:onStartOrMoveHighlightIndicator({ 0, 1 }))
            assert.is_true(keyselection:isActive())
            local y = centerY()
            keyselection:onStartOrMoveHighlightIndicator({ 0, 1 })
            assert.is_true(centerY() > y)
        end)

        it("should only use the fast dictionary mode with Down", function()
            G_reader_settings:makeTrue("highlight_non_touch_dict_mode")
            G_reader_settings:delSetting("highlight_action_on_single_word") -- open the dictionary directly
            for dy, expected in pairs{ [1] = true, [-1] = false } do
                keyselection:stopHighlightIndicator()
                keyselection:onStartOrMoveHighlightIndicator({ 0, dy })
                assert.are.equal(expected, keyselection._fast_dict_mode)
            end
            keyselection:stopHighlightIndicator()
            assert.is_nil(keyselection._fast_dict_mode)
        end)

        it("should stay active when turning the page", function()
            readerui.rolling:onGotoViewRel(1)
            assert.is_true(keyselection:isActive())
            assert.is_true(readerui.document:isXPointerInCurrentPage(keyselection._previous_indicator_word.pos0))
        end)

        it("should not select anything when turning the page with nothing selected", function()
            keyselection:highlightPress(true)
            move(-1, 0)
            assert.is_nil(highlight.selected_text)
            readerui.rolling:onGotoViewRel(1)
            assert.is_true(keyselection:isActive())
            assert.is_falsy(highlight.select_mode)
            assert.is_nil(highlight.selected_text)
            assert.are.equal(0, #readerui.annotation.annotations)
            -- a selection can be started there
            keyselection:highlightPress(true)
            local first = highlight.selected_text.text
            move(1, 0)
            assert.are.equal(first, highlight.selected_text.text:sub(1, #first))
            assert.is_true(#highlight.selected_text.text > #first)
        end)

        it("should stop when a keyboard is disconnected", function()
            keyselection:onPhysicalKeyboardDisconnected()
            assert.is_false(keyselection:isActive())
            keyselection:registerKeyEvents()
        end)
    end)

    it("should redraw the selection when it moves to the same text elsewhere", function()
        local path = require("datastorage"):getDataDir() .. "/same_words.html"
        local file = io.open(path, "w")
        file:write("<html><body><p>same</p><p>same</p></body></html>")
        file:close()
        local orig_hasDPad = Device.hasDPad
        Device.hasDPad = function() return true end
        G_reader_settings:makeTrue("highlight_non_touch_ibeam")
        UIManager:quit()
        local readerui = ReaderUI:new{
            dimen = Screen:getSize(),
            document = DocumentRegistry:openDocument(path),
            _testsuite = true,
        }
        finally(function()
            UIManager:quit()
            readerui:onClose()
            Device.hasDPad = orig_hasDPad
            G_reader_settings:delSetting("highlight_non_touch_ibeam")
            os.remove(path)
        end)
        UIManager:show(readerui)
        local keyselection, highlight = readerui.keyselection, readerui.highlight
        keyselection:startHighlightIndicator()
        keyselection:moveHighlightIndicator({ 0, -1 })
        keyselection:moveHighlightIndicator({ 0, -1 })
        keyselection:moveHighlightIndicator({ 0, 1 })
        keyselection:highlightPress(true)
        assert.are.equal("same", highlight.selected_text.text)
        local y = highlight.selected_text.sboxes[1].y
        local redrawn = false
        local orig_setDirty = UIManager.setDirty
        UIManager.setDirty = function(this, widget, mode, region, ...)
            if widget == highlight.dialog and not region then redrawn = true end
            return orig_setDirty(this, widget, mode, region, ...)
        end
        keyselection:moveHighlightIndicator({ 0, -1 })
        UIManager.setDirty = orig_setDirty
        assert.are.equal("same", highlight.selected_text.text)
        assert.is_true(highlight.selected_text.sboxes[1].y < y)
        assert.is_true(redrawn)
        keyselection:stopHighlightIndicator(true)
    end)

    it("should add its settings to the menu", function()
        local orig_isTouchDevice, orig_useDPadAsActionKeys = Device.isTouchDevice, Device.useDPadAsActionKeys
        local keyselection = setmetatable({}, { __index = require("apps/reader/modules/readerkeyselection") })
        local function getMenu(is_touch, use_dpad)
            Device.isTouchDevice = function() return is_touch end
            Device.useDPadAsActionKeys = function() return use_dpad end
            local menu_items = {}
            keyselection:addToMainMenu(menu_items)
            return menu_items
        end
        local touch = getMenu(true, false)
        local non_touch = getMenu(false, false)
        local action_keys = getMenu(false, true)
        Device.isTouchDevice, Device.useDPadAsActionKeys = orig_isTouchDevice, orig_useDPadAsActionKeys

        assert.are.equal(1, #touch.selection_text.sub_item_table)
        -- only needed when no key can start the selection
        assert.is_nil(touch.start_content_selection)
        assert.is_truthy(non_touch.start_content_selection)
        assert.is_nil(action_keys.start_content_selection)
    end)

    describe("line lookup in PDF documents", function()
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
            orig_hasDPad = Device.hasDPad
            Device.hasDPad = function() return true end
            G_reader_settings:makeTrue("highlight_non_touch_ibeam")
            keyselection._previous_indicator_pos = nil
            UIManager:quit()
            UIManager:show(readerui)
            keyselection:startHighlightIndicator()
        end)
        after_each(function()
            keyselection:stopHighlightIndicator(true)
            readerui.highlight:clear()
            Device.hasDPad = orig_hasDPad
            G_reader_settings:delSetting("highlight_non_touch_ibeam")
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

        it("should show crosshairs by default, and keep the first word selected when going back", function()
            local highlight = readerui.highlight
            keyselection:stopHighlightIndicator()
            G_reader_settings:delSetting("highlight_non_touch_ibeam")
            keyselection:startHighlightIndicator()
            local overlay = keyselection._indicator_overlay
            assert.is_false(overlay.is_ibeam)
            -- go to the middle of a line
            local line_idx, word_idx, lines = current()
            while word_idx < 3 or word_idx > #lines[line_idx].words - 2 do
                keyselection:moveHighlightIndicator({1, 0})
                line_idx, word_idx = current()
            end
            keyselection:highlightPress(true)
            local first = highlight.selected_text.text
            for i = 1, 2 do
                keyselection:moveHighlightIndicator({-1, 0})
                local l, w = current()
                assert.are.same({ line_idx, word_idx - i }, { l, w })
                assert.are.equal(" " .. first, highlight.selected_text.text:sub(-#first - 1))
            end
            keyselection:moveHighlightIndicator({0, -1})
            assert.are.equal(" " .. first, highlight.selected_text.text:sub(-#first - 1))
            assert.are.equal(2, #highlight.selected_text.sboxes)
            assert.is_false(overlay.is_ibeam)
            assert.are.same(keyselection._current_indicator_pos, overlay.indicator_rect)
        end)

        it("should not start, nor move, on pages without words", function()
            local document = readerui.document
            local highlight = readerui.highlight
            local orig_getDisplayedTextBoxes = document.getDisplayedTextBoxes
            local orig_disableLongHoldReachedAction = highlight.disableLongHoldReachedAction
            local is_disabled = false
            finally(function()
                document.getDisplayedTextBoxes = orig_getDisplayedTextBoxes
                highlight.disableLongHoldReachedAction = orig_disableLongHoldReachedAction
            end)
            -- as when going to such a page
            document.getDisplayedTextBoxes = function() return {} end
            keyselection._paging_lines_key = nil
            local rect = keyselection._current_indicator_pos
            keyselection:moveHighlightIndicator({0, 1})
            keyselection:moveHighlightIndicator({1, 0, true})
            assert.are.equal(rect, keyselection._current_indicator_pos)
            assert.is_true(keyselection:stopHighlightIndicator(true))

            highlight.disableLongHoldReachedAction = function() is_disabled = true end
            keyselection:startHighlightIndicator()
            assert.is_false(keyselection:isActive())
            assert.is_nil(keyselection._indicator_overlay)
            assert.is_false(is_disabled)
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
