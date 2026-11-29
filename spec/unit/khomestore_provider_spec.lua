describe("khomestore provider interface", function()
    local Provider

    local function book(overrides)
        local b = {
            id = "b1",
            title = "A Title",
            authors = { "An Author" },
            formats = { { format = "EPUB", drm = "none" } },
        }
        for k, v in pairs(overrides or {}) do
            b[k] = v
        end
        return b
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomestore.koplugin/?.lua;" .. package.path
        Provider = require("khomestore_provider")
    end)

    describe("book schema", function()
        it("accepts a minimal record", function()
            assert.is_true(Provider.validate(book()))
        end)

        it("accepts a full record, with or without a cover", function()
            local full = book{
                blurb = "About the book.",
                price = { amount = 499, currency = "USD" },
                formats = {
                    { format = "EPUB", drm = "none", size = 1234, sha256 = string.rep("ab", 32) },
                    { format = "PDF", drm = "lcp" },
                },
                language = "en",
                publisher = "A Press",
                published = 2021,
                categories = { "fiction" },
                isbn = "9790000000001",
                url = "https://example.com/book/1",
            }
            assert.is_true(Provider.validate(full))
            full.cover = "https://example.com/cover.jpg"
            assert.is_true(Provider.validate(full))
            full.cover = "/tmp/cover.png"
            assert.is_true(Provider.validate(full))
        end)

        it("accepts a book without formats or authors (it just can't be shown)", function()
            assert.is_true(Provider.validate(book{ formats = {} }))
            assert.is_true(Provider.validate(book{ authors = {} }))
        end)

        it("rejects records that break the schema", function()
            local bad = {
                "not a table",
                book{ id = "" },
                book{ id = 7 },
                book{ title = "" },
                book{ authors = "One Author" },
                book{ authors = { 1, 2 } },
                book{ authors = { first = "A" } },
                book{ formats = "EPUB" },
                book{ formats = { "EPUB" } },
                book{ formats = { { format = "MOBI", drm = "none" } } },
                book{ formats = { { format = "EPUB", drm = "maybe" } } },
                book{ formats = { { format = "EPUB" } } },
                book{ formats = { { format = "EPUB", drm = "none", sha256 = "abc" } } },
                book{ formats = { { format = "EPUB", drm = "none", size = -1 } } },
                book{ price = 499 },
                book{ price = { amount = 4.99, currency = "USD" } },
                book{ price = { amount = -1, currency = "USD" } },
                book{ price = { amount = 499, currency = "dollars" } },
                book{ price = { amount = 499 } },
                book{ published = "2021" },
                book{ published = 2021.5 },
                book{ categories = "fiction" },
                book{ url = "ftp://example.com/x" },
                book{ url = "javascript:alert(1)" },
                book{ blurb = 12 },
                book{ cover = {} },
            }
            for i, b in ipairs(bad) do
                local ok, why = Provider.validate(b)
                assert.is_false(ok, "record " .. i .. " should be rejected")
                assert.is_string(why)
            end
        end)
    end)

    describe("isDrmFree", function()
        local function with(...)
            local formats, args = {}, { ... }
            for i = 1, #args, 2 do
                table.insert(formats, { format = args[i], drm = args[i + 1] })
            end
            return book{ formats = formats }
        end

        it("is true when every format is free of copy protection", function()
            assert.is_true(Provider.isDrmFree(with("EPUB", "none")))
            assert.is_true(Provider.isDrmFree(with("EPUB", "none", "PDF", "none")))
        end)

        it("is false when any format is protected (mixed)", function()
            assert.is_false(Provider.isDrmFree(with("EPUB", "none", "PDF", "lcp")))
            assert.is_false(Provider.isDrmFree(with("EPUB", "adobe", "PDF", "none")))
        end)

        it("is false for protected and unknown formats", function()
            assert.is_false(Provider.isDrmFree(with("EPUB", "lcp")))
            assert.is_false(Provider.isDrmFree(with("EPUB", "adobe")))
            assert.is_false(Provider.isDrmFree(with("EPUB", "unknown")))
            assert.is_false(Provider.isDrmFree(with("EPUB", "none", "PDF", "unknown")))
        end)

        it("is false without formats, or with nonsense", function()
            assert.is_false(Provider.isDrmFree(book{ formats = {} }))
            assert.is_false(Provider.isDrmFree(book{ formats = false }))
            assert.is_false(Provider.isDrmFree(nil))
            assert.is_false(Provider.isDrmFree({}))
            assert.is_false(Provider.isDrmFree(book{ formats = { { format = "EPUB" } } }))
            assert.is_false(Provider.isDrmFree(book{ formats = { { format = "EPUB", drm = "None" } } }))
            assert.is_false(Provider.isDrmFree(book{ formats = { { format = "MOBI", drm = "none" } } }))
            assert.is_false(Provider.isDrmFree(book{ formats = { "none" } }))
        end)
    end)

    describe("readableFormats", function()
        it("lists EPUB before PDF for a DRM-free book", function()
            local b = book{ formats = { { format = "PDF", drm = "none" }, { format = "EPUB", drm = "none" } } }
            assert.are.same({ "EPUB", "PDF" }, Provider.readableFormats(b))
        end)

        it("is empty for anything that is not wholly DRM-free", function()
            assert.are.same({}, Provider.readableFormats(book{ formats = {} }))
            assert.are.same({}, Provider.readableFormats(book{
                formats = { { format = "EPUB", drm = "none" }, { format = "PDF", drm = "adobe" } },
            }))
        end)
    end)

    describe("formatPrice", function()
        it("shows minor units as a price", function()
            assert.are.equal("$4.99", Provider.formatPrice({ amount = 499, currency = "USD" }))
            assert.are.equal("$12.00", Provider.formatPrice({ amount = 1200, currency = "USD" }))
            assert.are.equal("$0.05", Provider.formatPrice({ amount = 5, currency = "USD" }))
            assert.are.equal("£3.50", Provider.formatPrice({ amount = 350, currency = "GBP" }))
            assert.are.equal("€7.00", Provider.formatPrice({ amount = 700, currency = "EUR" }))
            assert.are.equal("¥500", Provider.formatPrice({ amount = 500, currency = "JPY" }))
            assert.are.equal("12.50 CHF", Provider.formatPrice({ amount = 1250, currency = "CHF" }))
        end)

        it("says Free for zero and nothing for no price", function()
            assert.are.equal("Free", Provider.formatPrice({ amount = 0, currency = "USD" }))
            assert.are.equal("", Provider.formatPrice(nil))
            assert.are.equal("", Provider.formatPrice({ amount = "4.99", currency = "USD" }))
        end)
    end)

    it("formats authors as one line", function()
        assert.are.equal("", Provider.formatAuthors(book{ authors = {} }))
        assert.are.equal("A", Provider.formatAuthors(book{ authors = { "A" } }))
        assert.are.equal("A and B", Provider.formatAuthors(book{ authors = { "A", "B" } }))
        assert.are.equal("A, B and C", Provider.formatAuthors(book{ authors = { "A", "B", "C" } }))
    end)

    it("answers every call of an unimplemented provider with one sentence", function()
        local p = Provider:new()
        for name, enabled in pairs(p:capabilities()) do
            assert.is_false(enabled, name)
        end
        local calls = {
            function(cb) p:home(cb) end,
            function(cb) p:categories(cb) end,
            function(cb) p:browse("x", 1, cb) end,
            function(cb) p:search("x", 1, cb) end,
            function(cb) p:book("x", cb) end,
            function(cb) p:purchaseHandoff({}, cb) end,
            function(cb) p:signIn({}, cb) end,
            function(cb) p:library(cb) end,
            function(cb) p:download({}, "/tmp", nil, cb) end,
        }
        for __, fn in ipairs(calls) do
            local result, err
            fn(function(r, e) result, err = r, e end)
            assert.is_nil(result)
            assert.is_string(err)
            assert.is_truthy(err:match("^[^.]+%.$"))
        end
        assert.is_false(p:restoreSession({ token = "x" }))
    end)
end)
