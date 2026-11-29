describe("Readerwikipedia module", function()
    local ReaderWikipedia

    setup(function()
        require("commonrequire")
        ReaderWikipedia = require("apps/reader/modules/readerwikipedia")
    end)

    describe("initLanguages", function()
        local saved_wikipedia_languages, saved_language

        before_each(function()
            saved_wikipedia_languages = G_reader_settings:readSetting("wikipedia_languages")
            saved_language = G_reader_settings:readSetting("language")
            G_reader_settings:delSetting("wikipedia_languages")
            G_reader_settings:delSetting("language")
        end)
        after_each(function()
            G_reader_settings:saveSetting("wikipedia_languages", saved_wikipedia_languages)
            G_reader_settings:saveSetting("language", saved_language)
        end)

        local function getLanguages(book_language)
            local wikipedia = {
                wiki_languages = {},
                view = {},
                ui = { doc_props = { language = book_language } },
            }
            ReaderWikipedia.initLanguages(wikipedia)
            return wikipedia.wiki_languages
        end

        it("should use 2-letter book languages as is", function()
            assert.are.same({ "fr", "en" }, getLanguages("fr"))
            assert.are.same({ "en" }, getLanguages("EN"))
            assert.are.same({ "zh", "en" }, getLanguages("zh-CN"))
        end)
        it("should convert 3-letter book languages to 2-letter Wikipedia languages", function()
            assert.are.same({ "en" }, getLanguages("ENG"))
            assert.are.same({ "en" }, getLanguages("eng"))
            assert.are.same({ "fr", "en" }, getLanguages("fra"))
            assert.are.same({ "de", "en" }, getLanguages("Deu"))
        end)
        it("should convert 3-letter book languages with a region", function()
            assert.are.same({ "en" }, getLanguages("eng-US"))
            assert.are.same({ "pt", "en" }, getLanguages("por_BR"))
        end)
        it("should keep 3-letter book languages without a 2-letter code", function()
            assert.are.same({ "haw", "en" }, getLanguages("haw"))
        end)
    end)
end)
