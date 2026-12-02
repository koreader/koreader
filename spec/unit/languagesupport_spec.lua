describe("LanguageSupport selection callbacks", function()
    local LanguageSupport
    local language_support, callbacks

    setup(function()
        require("commonrequire")
        LanguageSupport = require("languagesupport")
    end)

    before_each(function()
        callbacks = {}
        language_support = LanguageSupport:new{
            ui = { doc_props = { language = "ja" } },
            document = {
                getLanguageSupportCallbacks = function() return callbacks end,
            },
            plugins = {
                japanese = {
                    supportsLanguage = function(_, language) return language == "ja" end,
                    onWordSelection = function() return { 4, 5 } end,
                },
            },
        }
    end)

    it("returns the complete selection supplied by the callback", function()
        local selection = {
            text = "辞書",
            pos0 = 4,
            pos1 = 5,
            sboxes = { { x = 10, y = 20, w = 30, h = 40 } },
            custom_metadata = "preserved",
        }
        callbacks.get_selection = function(pos0, pos1)
            assert.equal(4, pos0)
            assert.equal(5, pos1)
            return selection
        end

        local result = language_support:improveWordSelection{ text = "辞", pos0 = 4, pos1 = 4 }

        assert.equal(selection, result)
        assert.same(selection.sboxes, result.sboxes)
        assert.equal("preserved", result.custom_metadata)
    end)

    it("accepts a selection without screen boxes", function()
        callbacks.get_selection = function(pos0, pos1)
            return { text = "辞書", pos0 = pos0, pos1 = pos1 }
        end

        local result = language_support:improveWordSelection{ text = "辞", pos0 = 4, pos1 = 4 }

        assert.same({ text = "辞書", pos0 = 4, pos1 = 5 }, result)
    end)

    it("returns nil when the callback cannot create a selection", function()
        callbacks.get_selection = function() return nil end

        assert.is_nil(language_support:improveWordSelection{ text = "辞", pos0 = 4, pos1 = 4 })
    end)
end)
