describe("TextBoxWidget module", function()
    local TextBoxWidget, Font
    setup(function()
        require("commonrequire")
        Font = require("ui/font")
        TextBoxWidget = require("ui/widget/textboxwidget")
    end)

    it("should select the correct word on HoldWord event", function()
        local tw = TextBoxWidget:new{
            dimen = {x = 0, y = 0},
            face = Font:getFace("cfont", 25),
            text = 'YOOOOOOOOOOOOOOOO\nFoo.\nBar.\nFoo welcomes Bar into the fun.',
        }

        local pos={x=110,y=4}
        tw:onHoldStartText(nil, {pos=pos})
        tw:onHoldReleaseText(function(w)
            assert.is.same(w, 'YOOOOOOOOOOOOOOOO')
        end, {pos=pos})

        pos={x=0,y=50}
        tw:onHoldStartText(nil, {pos=pos})
        tw:onHoldReleaseText(function(w)
            assert.is.same(w, 'Foo')
        end, {pos=pos})

        pos={x=20,y=80}
        tw:onHoldStartText(nil, {pos=pos})
        tw:onHoldReleaseText(function(w)
            assert.is.same(w, 'Bar')
        end, {pos=pos})

        tw:onHoldStartText(nil, {pos={x=50, y=100}})
        tw:onHoldReleaseText(function(w)
            assert.is.same(w, 'welcomes Bar into')
        end, {pos={x=240, y=100}})

        tw:onHoldStartText(nil, {pos={x=20, y=80}})
        tw:onHoldReleaseText(function(w)
            assert.is.same(w, 'Bar.\nFoo welcomes Bar into')
        end, {pos={x=240, y=100}})

        --[[
        -- No more used, not implemented when use_xtext=true
        tw:onHoldWord(function(w)
            assert.is.same(w, 'YOOOOOOOOOOOOOOOO')
        end, {pos={x=110,y=4}})
        tw:onHoldWord(function(w)
            assert.is.same(w, 'Foo')
        end, {pos={x=0,y=50}})
        tw:onHoldWord(function(w)
            assert.is.same(w, 'Bar')
        end, {pos={x=20,y=80}})
        ]]--
    end)

    for _, use_xtext in ipairs{ true, false } do
        it("should apply a language-plugin highlight after hold release with use_xtext=" .. tostring(use_xtext), function()
            local tw = TextBoxWidget:new{
                dimen = { x = 0, y = 0 },
                face = Font:getFace("cfont", 25),
                text = "これは辞書です",
                width = 400, -- unscaled_size_check: ignore
                height = 100, -- unscaled_size_check: ignore
                use_xtext = use_xtext,
                highlight_text_selection = true,
            }

            local selection = tw:getLanguageSupportCallbacks().get_selection(4, 5)

            assert.same({ text = "辞書", pos0 = 4, pos1 = 5 }, selection)
            assert.is_nil(tw.hold_start_pos)
            assert.equal(4, tw.highlight_start_idx)
            assert.equal(5, tw.highlight_end_idx)
            assert.is_not_nil(tw.highlight_rects)
            assert.is_true(#tw.highlight_rects > 0)
            assert.is_true(tw:clearHighlight())
            assert.is_nil(tw.highlight_rects)
            tw:free()
        end)
    end

    it("should build text cache correctly", function()
        local tw = TextBoxWidget:new{
            dimen = {x = 0, y = 0},
            face = Font:getFace("cfont", 25),
            text = 'Hello World',
        }

        tw:_buildTextCache()
        assert.is_not_nil(tw._text_cache)
        assert.is_not_nil(tw._text_cache.lower)
        assert.is_not_nil(tw._text_cache.chars)
        assert.is_not_nil(tw._text_cache.char_to_byte)
        assert.is_not_nil(tw._text_cache.byte_to_char)
    end)

    it("should find text in widget", function()
        local tw = TextBoxWidget:new{
            dimen = {x = 0, y = 0, w = 400, h = 600},
            face = Font:getFace("cfont", 25),
            text = 'The quick brown fox jumps over the lazy dog',
            virtual_line_num = 1,
            lines_per_page = 10,
        }

        tw.vertical_string_list = {{offset = 1}}
        local result = tw:findText('quick')
        assert.is_true(result)
        assert.is_not_nil(tw.highlight_start_idx)
        assert.is_not_nil(tw.highlight_end_idx)
    end)

    it("should return false when finding nonexistent text", function()
        local tw = TextBoxWidget:new{
            dimen = {x = 0, y = 0, w = 400, h = 600},
            face = Font:getFace("cfont", 25),
            text = 'The quick brown fox',
            virtual_line_num = 1,
        }

        tw.vertical_string_list = {{offset = 1}}
        local result = tw:findText('xyz')
        assert.is_false(result)
    end)

    it("should clear search results", function()
        local tw = TextBoxWidget:new{
            dimen = {x = 0, y = 0, w = 400, h = 600},
            face = Font:getFace("cfont", 25),
            text = 'search test text',
            virtual_line_num = 1,
        }

        tw.search_term = 'test'
        tw._search_lower = 'test'
        tw._search_char_len = 4
        tw._match_page_list = {1}
        tw._match_page_index = 1
        tw.highlight_start_idx = 1
        tw.highlight_end_idx = 4

        tw:clearSearch(false)
        assert.is_nil(tw.search_term)
        assert.is_nil(tw._search_lower)
        assert.is_nil(tw._search_char_len)
        assert.is_nil(tw._match_page_list)
        assert.is_nil(tw._match_page_index)
    end)

    it("should build match page list correctly", function()
        local tw = TextBoxWidget:new{
            dimen = {x = 0, y = 0, w = 400, h = 600},
            face = Font:getFace("cfont", 25),
            text = 'foo bar foo baz foo',
            virtual_line_num = 1,
        }

        tw:_buildTextCache()
        tw._search_lower = 'foo'
        tw.getCharPageTopLineNumber = function(self, char) return 1 end

        tw:_buildMatchPageList()
        assert.is_not_nil(tw._match_page_list)
    end)

    it("should navigate to next page with matches", function()
        local tw = TextBoxWidget:new{
            dimen = {x = 0, y = 0, w = 400, h = 600},
            face = Font:getFace("cfont", 25),
            text = 'foo bar foo baz foo',
            virtual_line_num = 1,
            lines_per_page = 5,
        }

        tw._match_page_list = {1, 3, 5}
        tw.vertical_string_list = {{offset = 1}, {offset = 10}, {offset = 20}}

        local result = tw:findTextNextPage(1)
        assert.is_true(result)
    end)

    describe("image loading", function()
        local UIManager, scheduleIn, setDirty, scheduled, loads
        setup(function()
            UIManager = require("ui/uimanager")
            scheduleIn, setDirty = UIManager.scheduleIn, UIManager.setDirty
        end)
        before_each(function()
            scheduled, loads = {}, 0
            UIManager.scheduleIn = function(_, _, action) table.insert(scheduled, action) end
            UIManager.setDirty = function() end
        end)
        after_each(function()
            UIManager.scheduleIn, UIManager.setDirty = scheduleIn, setDirty
        end)

        -- A widget with some selected text, and an image whose loading is interrupted by a yield
        local function newWidget(dismissed)
            local tw = TextBoxWidget:new{
                dimen = require("ui/geometry"):new{x = 0, y = 0, w = 400, h = 300},
                face = Font:getFace("cfont", 20),
                width = 400,
                height = 300,
                text = ("some words to select "):rep(20),
                highlight_text_selection = true,
                images = {{
                    width = 100,
                    height = 80,
                    load_bb_func = function()
                        loads = loads + 1
                        coroutine.yield()
                        return dismissed
                    end,
                }},
            }
            tw.hold_start_pos = {x = 5, y = 5}
            tw.hold_end_pos = {x = 60, y = 5}
            return tw
        end

        for _, dismissed in ipairs({false, true}) do
            it("should not update a widget freed while loading, dismissed: " .. tostring(dismissed), function()
                local tw = newWidget(dismissed)
                local co = coroutine.create(tw.image_update_action)
                assert.is_true(coroutine.resume(co))
                tw:free()
                assert.is_true(coroutine.resume(co))
                assert.is_nil(tw._bb)
                assert.is.same(1, #scheduled)
            end)
        end

        it("should not update a widget freed after a dismissed load", function()
            local tw = newWidget(true)
            local co = coroutine.create(tw.image_update_action)
            assert.is_true(coroutine.resume(co))
            assert.is_true(coroutine.resume(co))
            assert.is.same(2, #scheduled)
            tw:free()
            scheduled[2]()
            assert.is_nil(tw._bb)
        end)

        it("should not start loading once freed", function()
            local tw = newWidget(false)
            local action = tw.image_update_action
            tw:free()
            assert.is_true(coroutine.resume(coroutine.create(action)))
            assert.is.same(0, loads)
        end)

        it("should still update a live widget", function()
            local tw = newWidget(false)
            local update = spy.on(tw, "update")
            local co = coroutine.create(tw.image_update_action)
            assert.is_true(coroutine.resume(co))
            assert.is_true(coroutine.resume(co))
            assert.spy(update).was_called(1)
            tw:free()
        end)
    end)
end)
