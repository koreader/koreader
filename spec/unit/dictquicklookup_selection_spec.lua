describe("DictQuickLookup text selection with keys", function()
    local Device, DictQuickLookup, UIManager
    local readerui, dict, looked_up
    local orig_hasDPad

    setup(function()
        require("commonrequire")
        disable_plugins()
        Device = require("device")
        orig_hasDPad = Device.hasDPad
        Device.hasDPad = function() return true end
        DictQuickLookup = require("ui/widget/dictquicklookup")
        UIManager = require("ui/uimanager")
        readerui = require("apps/reader/readerui"):new{
            dimen = Device.screen:getSize(),
            document = require("document/documentregistry"):openDocument("spec/front/unit/data/sample.txt"),
            _testsuite = true,
        }
        readerui.dictionary.onLookupWord = function(_, word)
            looked_up = word
            return true
        end
    end)
    teardown(function()
        readerui:onClose()
        Device.hasDPad = orig_hasDPad
    end)

    local texts = {
        text = "one two, three (four) five.\nsix a seven\n\neight nine ten",
        html = "<p>one two, three (four) five.</p><p>six a seven</p><p>eight nine ten</p>",
    }

    local function open(kind, more)
        local results = { { dict = "test", word = "word", definition = texts[kind], is_html = kind == "html" } }
        if more then
            table.insert(results, { dict = "test", word = "word", definition = more, is_html = kind == "html" })
        end
        looked_up = nil
        dict = DictQuickLookup:new{
            ui = readerui,
            word = "word",
            lookupword = "word",
            results = results,
        }
        UIManager:show(dict)
        UIManager:forceRePaint()
        -- from the first word
        dict._previous_indicator_pos = require("ui/geometry"):new{ x = 0, y = 0, w = 2, h = 2 }
        dict:onStartTextSelectorIndicator()
        UIManager:forceRePaint()
    end
    before_each(function()
        G_reader_settings:makeTrue("highlight_non_touch_ibeam")
    end)
    after_each(function()
        G_reader_settings:delSetting("highlight_non_touch_ibeam")
        if dict then
            UIManager:close(dict)
            dict = nil
        end
        UIManager:quit()
    end)

    local function move(dx, dy)
        dict:onMoveTextSelectorIndicator({ dx, dy })
        UIManager:forceRePaint()
    end
    local function press()
        dict:onTextSelectorPress()
        UIManager:forceRePaint()
    end
    local function clean(text)
        return text and text:gsub("^[%s%p]+", ""):gsub("[%s%p]+$", "")
    end
    -- selects the word at the cursor, and returns it
    local function current()
        local cursor = dict._text_selector_word
        return dict._text_selector_lines[cursor.line][cursor.word]
    end

    -- the horizontal center of the indicator, as drawn on the screen
    local function indicatorX()
        local left, right = math.huge, 0
        dict:_paintTextSelectorIndicator({ paintRect = function(_, x, _, w)
            left, right = math.min(left, x), math.max(right, x + w)
        end })
        return (left + right) / 2
    end

    for _, kind in ipairs{ "text", "html" } do
        it("should put the I-beam before the word, or after it once selected in " .. kind, function()
            open(kind)
            local _, widget = dict:_getScrollAndContentWidgets()
            local word = current()
            assert.is.near(widget.dimen.x + word.x, indicatorX(), 5)
            press()
            assert.is.near(widget.dimen.x + word.x + word.w, indicatorX(), 5)
            press()
        end)

        it("should go through all words in " .. kind, function()
            open(kind)
            local expected = { "one", "two", "three", "four", "five", "six", "a", "seven", "eight", "nine", "ten" }
            for i, word in ipairs(expected) do
                dict._previous_indicator_pos = nil
                if i > 1 then move(1, 0) end
                local rect = dict.nt_text_selector_indicator
                press()
                press()
                assert.are.equal(word, clean(looked_up))
                assert.is_nil(dict.nt_text_selector_indicator)
                dict:onStartTextSelectorIndicator() -- where we were
                assert.are.same(rect, dict.nt_text_selector_indicator)
            end
            for _ = 1, 10 do -- the query may be shown below
                move(1, 0)
            end
            local last = current()
            move(1, 0)
            assert.are.equal(last, current())
        end)

        it("should move by lines in " .. kind, function()
            open(kind)
            local y = current().y
            move(0, 1)
            assert.is_true(current().y > y)
            press()
            move(0, 1)
            press()
            assert.are.equal("six a seven\neight", (clean(looked_up):gsub("%s*\n%s*", "\n"):gsub("seven eight", "seven\neight")))
        end)

        it("should unselect the first word when going back before it in " .. kind, function()
            open(kind)
            move(1, 0)
            move(1, 0)
            local _, widget = dict:_getScrollAndContentWidgets()
            local function rects() return widget.highlight_rects and #widget.highlight_rects or 0 end
            press()
            assert.are.equal(1, rects())
            move(1, 0)
            move(-1, 0)
            assert.are.equal(1, rects())
            move(-1, 0)
            assert.are.equal(0, rects())
            move(-1, 0)
            assert.are.equal(1, rects())
            press()
            assert.are.equal("two", clean(looked_up))

            -- nothing selected: just stop
            looked_up = nil
            dict:onStartTextSelectorIndicator()
            press()
            move(-1, 0)
            press()
            assert.is_nil(looked_up)
            assert.is_nil(dict.nt_text_selector_indicator)
        end)

        it("should keep the first word selected with crosshairs in " .. kind, function()
            G_reader_settings:delSetting("highlight_non_touch_ibeam")
            open(kind)
            move(1, 0)
            move(1, 0)
            press()
            move(-1, 0)
            press()
            assert.are.equal("two, three", clean(looked_up))
            dict:onStartTextSelectorIndicator()
            move(1, 0)
            press()
            press()
            assert.are.equal("three", clean(looked_up))
        end)

        it("should select the word at the cursor with a mirrored UI in " .. kind, function()
            local BD = require("ui/bidi")
            local orig_mirroredUILayout = BD.mirroredUILayout
            BD.mirroredUILayout = function() return true end
            finally(function() BD.mirroredUILayout = orig_mirroredUILayout end)
            open(kind)
            local scroll_widget, widget = dict:_getScrollAndContentWidgets()
            assert.is_true(widget.dimen.x > scroll_widget.dimen.x) -- the scroll bar is on the left
            for _, use_ibeam in ipairs{ true, false } do
                G_reader_settings:saveSetting("highlight_non_touch_ibeam", use_ibeam)
                local word = current()
                local expected = widget.dimen.x + word.x + (use_ibeam and 0 or word.w / 2)
                assert.is.near(expected, indicatorX(), 5)
            end
            for _, expected in ipairs{ "one", "two", "three" } do
                press()
                press()
                assert.are.equal(expected, clean(looked_up))
                dict:onStartTextSelectorIndicator()
                move(1, 0)
            end
        end)

        it("should follow the text when showing another result in " .. kind, function()
            open(kind, kind == "html" and "<p>other</p>" or "other")
            move(0, 1)
            press()
            dict:onReadNextResult()
            UIManager:forceRePaint()
            for _ = 1, 5 do
                move(0, -1)
            end
            press()
            press()
            assert.are.equal("other", clean(looked_up))
        end)
    end

    it("should wrap around in the line on devices without a usable Left key", function()
        local orig_hasFewKeys = Device.hasFewKeys
        Device.hasFewKeys = function() return true end
        finally(function() Device.hasFewKeys = orig_hasFewKeys end)
        open("text")
        local first = current()
        local nb_words = #dict._text_selector_lines[1]
        assert.are.equal(5, nb_words)
        for _ = 1, nb_words - 1 do
            move(1, 0)
            assert.are_not.equal(first, current())
        end
        move(1, 0)
        assert.are.equal(first, current())
        -- other lines are still reachable
        move(0, 1)
        assert.are.equal(2, dict._text_selector_word.line)
        move(0, -1)
        -- and the first word stays selected when coming back to it
        press()
        for _ = 1, nb_words do
            move(1, 0)
        end
        press()
        assert.are.equal("one", clean(looked_up))
    end)

    it("should not start when there are no words", function()
        open("text", "...")
        dict:onStopTextSelectorIndicator()
        dict:onReadNextResult()
        UIManager:forceRePaint()
        assert.is_false(dict:onStartTextSelectorIndicator())
        assert.is_nil(dict.nt_text_selector_indicator)
        assert.is_not_false(dict.button_table.key_events_enabled) -- the buttons are still usable
        assert.is_false(dict:onTextSelectorPress())
        assert.is_false(dict:onMoveTextSelectorIndicator({ 1, 0 }))
    end)

    it("should cope with showing a result without words", function()
        open("text", "...")
        dict:onReadNextResult()
        UIManager:forceRePaint()
        assert.is_nil(dict._text_selector_word)
        move(1, 0)
        -- words are found again when going back
        dict:onReadPrevResult()
        UIManager:forceRePaint()
        assert.is_truthy(dict._text_selector_word)
        dict:onReadNextResult()
        UIManager:forceRePaint()
        press()
        assert.is_nil(dict.nt_text_selector_indicator)
        assert.is_nil(looked_up)
    end)
end)
