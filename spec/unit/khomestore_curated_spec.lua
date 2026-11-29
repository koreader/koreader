describe("khomestore curated picks", function()
    local Curated, Provider, Store

    local function get(fn)
        local result, err, called
        fn(function(r, e) result, err, called = r, e, true end)
        assert.is_true(called)
        return result, err
    end

    local function entry(overrides)
        local e = {
            id = "pick-one",
            title = "A Checked Title",
            author = "Some Author",
            blurb = "What it is about.",
            formats = { { format = "EPUB", drm = "none" } },
            buy_url = "https://shop.example/books/a-checked-title",
            categories = { "fiction" },
            checked = "2026-01-31",
        }
        for k, v in pairs(overrides or {}) do
            if v == false then e[k] = nil else e[k] = v end
        end
        return e
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomestore.koplugin/?.lua;" .. package.path
        Curated = require("khomestore_curated")
        Provider = require("khomestore_provider")
        Store = require("khomestore_store")
    end)

    it("ships with an empty list and no product links", function()
        assert.are.same({}, require("khomestore_curated_data"))
        local f = assert(io.open("plugins/khomestore.koplugin/khomestore_curated_data.lua", "r"))
        local text = f:read("*a")
        f:close()
        -- The examples are comments, and point at a reserved example domain.
        for url in text:gmatch("https?://[%w%.%-]+") do
            assert.are.equal("https://shop.example", url)
        end
        local shipped = Curated:new()
        assert.are.equal(0, #shipped.books)
        for name, enabled in pairs(shipped:capabilities()) do
            assert.is_false(enabled, name)
        end
        assert.are.same({ featured = {}, new = {}, bestsellers = {} }, (get(function(cb) shipped:home(cb) end)))
    end)

    it("turns checked entries into valid, DRM-free book records", function()
        local curated = Curated:new{ data = {
            entry(),
            entry{ id = "pick-two", title = "Another One", author = false, authors = { "Ann", "Bo" }, categories = { "history" },
                   price = { amount = 999, currency = "USD" },
                   formats = { { format = "EPUB", drm = "none" }, { format = "PDF", drm = "none" } } },
        } }
        assert.are.equal(2, #curated.books)
        for __, book in ipairs(curated.books) do
            assert.is_true(Provider.validate(book))
            assert.is_true(Provider.isDrmFree(book))
        end
        assert.are.same({ "Some Author" }, curated.books[1].authors)
        assert.are.equal("https://shop.example/books/a-checked-title", curated.books[1].url)
        local caps = curated:capabilities()
        assert.is_true(caps.search and caps.browse and caps.purchase_handoff)
        assert.is_false(caps.library or caps.download or caps.sign_in)
        assert.are.same({ { id = "fiction", title = "Fiction" }, { id = "history", title = "History" } },
            (get(function(cb) curated:categories(cb) end)))
        assert.are.equal(1, #get(function(cb) curated:browse("history", 1, cb) end).items)
        assert.are.equal(1, #get(function(cb) curated:search("CHECKED", 1, cb) end).items)
        assert.are.equal(2, #get(function(cb) curated:search("a", 1, cb) end).items)
        assert.are.equal("pick-two", get(function(cb) curated:search("bo", 1, cb) end).items[1].id)
        assert.are.equal(0, #get(function(cb) curated:search("", 1, cb) end).items)
        assert.are.equal("pick-two", get(function(cb) curated:book("pick-two", cb) end).id)
        assert.is_nil((get(function(cb) curated:book("nope", cb) end)))
    end)

    it("leaves out entries that break the rules", function()
        local curated = Curated:new{ data = {
            entry{ id = "lcp", formats = { { format = "EPUB", drm = "lcp" } } },
            entry{ id = "unknown", formats = { { format = "EPUB", drm = "unknown" } } },
            entry{ id = "mixed", formats = { { format = "EPUB", drm = "none" }, { format = "PDF", drm = "adobe" } } },
            entry{ id = "no-formats", formats = {} },
            entry{ id = "http", buy_url = "http://shop.example/x" },
            entry{ id = "no-url", buy_url = false },
            entry{ id = "unchecked", checked = false },
            entry{ id = "no-blurb", blurb = false },
            entry{ id = "no-author", author = false },
            entry{ id = "good" },
            entry{ id = "good" }, -- same id twice
            "junk",
        } }
        assert.are.equal(1, #curated.books)
        assert.are.equal("good", curated.books[1].id)
    end)

    it("hands off to the shop's page, with the affiliate tag when one is set", function()
        local curated = Curated:new{ data = { entry(), entry{ id = "q", buy_url = "https://shop.example/b?id=7#reviews" } } }
        local book = curated.books[1]
        local link = get(function(cb) curated:purchaseHandoff(book, cb) end)
        assert.are.equal("https://shop.example/books/a-checked-title", link.url)
        assert.is_string(link.note)

        G_reader_settings:saveSetting("khome_store_affiliate_tag", "ref=khome-123")
        link = get(function(cb) curated:purchaseHandoff(book, cb) end)
        local with_query = get(function(cb) curated:purchaseHandoff(curated.books[2], cb) end)
        G_reader_settings:saveSetting("khome_store_affiliate_tag", "not a tag & <script>")
        local bad_tag = get(function(cb) curated:purchaseHandoff(book, cb) end)
        G_reader_settings:delSetting("khome_store_affiliate_tag")
        assert.are.equal("https://shop.example/books/a-checked-title?ref=khome-123", link.url)
        assert.are.equal("https://shop.example/b?id=7&ref=khome-123#reviews", with_query.url)
        assert.are.equal("https://shop.example/books/a-checked-title", bad_tag.url)

        assert.is_nil((get(function(cb) curated:purchaseHandoff({ id = "nope" }, cb) end)))
    end)

    it("works through the facade", function()
        local store = Store:new{ provider_instance = Curated:new{ data = { entry() }, affiliate_tag = "aff=1" } }
        local sections = get(function(cb) store:sections(cb) end)
        assert.are.equal(1, #sections)
        assert.are.equal("featured", sections[1].id)
        local link = get(function(cb) store:buyLink(sections[1].items[1], cb) end)
        assert.are.equal("https://shop.example/books/a-checked-title?aff=1", link.url)
        local result, err = get(function(cb) store:myBooks(cb) end)
        assert.is_nil(result)
        assert.is_string(err)
    end)
end)
