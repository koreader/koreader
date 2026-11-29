describe("khomestore DRM-free gate", function()
    local Filter, Mock, Provider, Secrets, Store

    local function book(id, ...)
        local formats, args = {}, { ... }
        for i = 1, #args, 2 do
            table.insert(formats, { format = args[i], drm = args[i + 1] })
        end
        return { id = id, title = "Title " .. id, authors = { "Author" }, formats = formats }
    end

    local function ids(list)
        local out = {}
        for __, b in ipairs(list) do
            table.insert(out, b.id)
        end
        return out
    end

    -- Every book in `list` must be provably DRM-free.
    local function assertClean(list)
        for __, b in ipairs(list) do
            assert.is_true(Provider.isDrmFree(b), b.id .. " is not DRM-free")
            for __, f in ipairs(b.formats) do
                assert.are.equal("none", f.drm)
            end
        end
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomestore.koplugin/?.lua;" .. package.path
        Filter = require("khomestore_filter")
        Mock = require("khomestore_mock")
        Provider = require("khomestore_provider")
        Secrets = require("khomestore_secrets")
        Store = require("khomestore_store")
        Secrets.file = require("datastorage"):getDataDir() .. "/filter-spec.session"
        Secrets.clear()
    end)

    teardown(function()
        Secrets.clear()
        Secrets.file = nil
    end)

    describe("on its own", function()
        local free, both, lcp, adobe, unknown, mixed, none_listed

        before_each(function()
            free = book("free", "EPUB", "none")
            both = book("both", "EPUB", "none", "PDF", "none")
            lcp = book("lcp", "EPUB", "lcp")
            adobe = book("adobe", "PDF", "adobe")
            unknown = book("unknown", "EPUB", "unknown")
            mixed = book("mixed", "EPUB", "none", "PDF", "lcp")
            none_listed = book("empty")
        end)

        it("keeps only provably DRM-free books, in order", function()
            local kept, dropped = Filter.books({ lcp, free, adobe, unknown, both, mixed, none_listed })
            assert.are.same({ "free", "both" }, ids(kept))
            assert.are.equal(5, dropped)
        end)

        it("drops records that don't follow the schema, even if they claim to be free", function()
            local broken = book("broken", "EPUB", "none")
            broken.title = nil
            local kept, dropped = Filter.books({ broken, "nonsense", free })
            assert.are.same({ "free" }, ids(kept))
            assert.are.equal(2, dropped)
        end)

        it("passes a single book or nothing", function()
            assert.are.equal(free, Filter.book(free))
            assert.is_nil(Filter.book(lcp))
            assert.is_nil(Filter.book(unknown))
            assert.is_nil(Filter.book(mixed))
            assert.is_nil(Filter.book(none_listed))
            assert.is_nil(Filter.book(nil))
        end)

        it("filters every section of a front page", function()
            local home = Filter.home({ featured = { lcp, free }, new = { unknown }, bestsellers = { both, adobe } })
            assert.are.same({ "free" }, ids(home.featured))
            assert.are.same({}, ids(home.new))
            assert.are.same({ "both" }, ids(home.bestsellers))
            assert.are.same({}, Filter.home(nil))
        end)

        it("filters a page and does not pass on the provider's totals", function()
            local page = Filter.page({ items = { free, lcp }, page = 2, has_more = true, total = 40 })
            assert.are.same({ "free" }, ids(page.items))
            assert.are.equal(2, page.page)
            assert.is_true(page.has_more)
            assert.is_nil(page.total)
        end)

        it("keeps protected purchases out of the library but counts them", function()
            local lib = Filter.library({ free, lcp, both, adobe })
            assert.are.same({ "free", "both" }, ids(lib.items))
            assert.are.equal(2, lib.hidden_count)
            assert.are.equal("2 purchases use copy protection and can't be read here.", lib.note)
        end)

        it("words the note for one hidden purchase, and has none when nothing is hidden", function()
            local one = Filter.library({ free, unknown })
            assert.are.equal(1, one.hidden_count)
            assert.are.equal("1 purchase uses copy protection and can't be read here.", one.note)
            local clean = Filter.library({ free })
            assert.are.equal(0, clean.hidden_count)
            assert.is_nil(clean.note)
        end)
    end)

    describe("in the facade", function()
        local mock, store

        local function get(fn)
            local result, err, called
            fn(function(r, e) result, err, called = r, e, true end)
            assert.is_true(called, "the callback was not called")
            return result, err
        end

        -- The ids of every mock book that must never be shown.
        local function protectedIds()
            local list = {}
            for __, b in ipairs(mock.catalog) do
                if not Provider.isDrmFree(b) then table.insert(list, b.id) end
            end
            return list
        end

        before_each(function()
            mock = Mock:new{ latency = 0 }
            store = Store:new{ provider_instance = mock }
        end)

        it("has protected books in the mock catalog to hide in the first place", function()
            local kinds = {}
            for __, b in ipairs(mock.catalog) do
                for __, f in ipairs(b.formats) do
                    kinds[f.drm] = true
                end
            end
            assert.is_true(kinds.none and kinds.lcp and kinds.adobe and kinds.unknown)
            assert.is_true(#protectedIds() >= 10)
        end)

        it("does not expose the provider", function()
            for __, v in pairs(store) do
                assert.are_not.equal(mock, v)
            end
            assert.is_nil(store.provider)
            assert.is_nil(next(store))
        end)

        it("hides protected books on the front page", function()
            local raw = get(function(cb) mock:home(cb) end)
            local raw_count, shown = #raw.featured + #raw.new + #raw.bestsellers, 0
            local sections = get(function(cb) store:sections(cb) end)
            assert.is_true(#sections > 0)
            for __, section in ipairs(sections) do
                assert.is_string(section.title)
                assertClean(section.items)
                shown = shown + #section.items
            end
            assert.is_true(shown > 0)
            assert.is_true(shown < raw_count)
        end)

        it("hides protected books in every category", function()
            local categories = get(function(cb) store:categories(cb) end)
            assert.are.equal(8, #categories)
            local shown = 0
            for __, category in ipairs(categories) do
                local page = 1
                while page do
                    local result = get(function(cb) store:browse(category.id, page, cb) end)
                    assertClean(result.items)
                    shown = shown + #result.items
                    page = result.next_page
                end
            end
            assert.are.equal(#mock.catalog - #protectedIds(), shown)
        end)

        it("hides protected books in search results", function()
            -- "the" matches most of the catalog, protected titles included.
            local seen, page = {}, 1
            while page do
                local result = get(function(cb) store:search("the", page, cb) end)
                assertClean(result.items)
                for __, b in ipairs(result.items) do seen[b.id] = true end
                page = result.next_page
            end
            assert.is_truthy(next(seen))
            for __, id in ipairs(protectedIds()) do
                assert.is_nil(seen[id])
            end
            -- Searching for a protected title by name finds nothing.
            local result = get(function(cb) store:search("What the Ferryman Owed", 1, cb) end)
            assert.are.same({}, result.items)
        end)

        it("refuses to return a protected book by id", function()
            for __, id in ipairs(protectedIds()) do
                local result, err = get(function(cb) store:book(id, cb) end)
                assert.is_nil(result)
                assert.are.equal("This book isn't available here.", err)
            end
            local ok = get(function(cb) store:book("mock-001", cb) end)
            assert.are.equal("mock-001", ok.id)
        end)

        it("refuses a buy link for a protected book, even for a doctored record", function()
            local doctored = book("mock-003", "EPUB", "none")
            local result, err = get(function(cb) store:buyLink(doctored, cb) end)
            assert.is_nil(result)
            assert.is_string(err)
        end)

        it("hides protected purchases and says how many", function()
            get(function(cb) store:signIn({ email = "reader@example.com", password = "x" }, cb) end)
            local raw = get(function(cb) mock:library(cb) end)
            local lib = get(function(cb) store:myBooks(cb) end)
            assertClean(lib.items)
            assert.are.equal(2, lib.hidden_count)
            assert.are.equal(#raw - 2, #lib.items)
            assert.are.equal("2 purchases use copy protection and can't be read here.", lib.note)
        end)

        it("refuses to download a protected purchase", function()
            get(function(cb) store:signIn({ email = "reader@example.com", password = "x" }, cb) end)
            local dir = require("datastorage"):getDataDir() .. "/filter-spec-library"
            require("util").makePath(dir)
            local guarded = Store:new{ provider_instance = mock, library_dir = dir }
            -- mock-003 is a purchase with LCP; pretend the UI got hold of a record for it.
            local result, err = get(function(cb)
                guarded:download(book("mock-003", "EPUB", "none"), nil, cb)
            end)
            assert.is_nil(result)
            assert.is_string(err)
            for entry in require("libs/libkoreader-lfs").dir(dir) do
                assert.is_truthy(entry == "." or entry == "..", "unexpected file " .. entry)
            end
        end)

        it("still hides everything after switching providers", function()
            local switching = Store:new{ provider = "curated", provider_options = { mock = { latency = 0 } } }
            assert.are.equal("curated", switching:providerId())
            assert.is_true(switching:setProvider("mock"))
            assert.are.equal("mock", switching:providerId())
            for __, id in ipairs(protectedIds()) do
                local result = get(function(cb) switching:book(id, cb) end)
                assert.is_nil(result)
            end
            local sections = get(function(cb) switching:sections(cb) end)
            for __, section in ipairs(sections) do
                assertClean(section.items)
            end
            assert.is_true(switching:setProvider("ebookscom"))
            assert.is_nil((get(function(cb) switching:book("mock-003", cb) end)))
            assert.is_true(switching:setProvider("mock"))
            assert.is_nil((get(function(cb) switching:book("mock-003", cb) end)))
            assert.is_false(switching:setProvider("nonsense"))
            G_reader_settings:delSetting("khome_store_provider")
        end)

        it("hides a provider that lies in the record it returns for an id", function()
            local Liar = Provider:extend{ id = "liar" }
            function Liar:book(id, callback)
                callback(book("some-other-id", "EPUB", "none"))
            end
            function Liar:home(callback)
                callback({ featured = { book("x", "EPUB", "lcp"), "junk", book("y", "EPUB", "none") } })
            end
            local lying = Store:new{ provider_instance = Liar:new() }
            assert.is_nil((get(function(cb) lying:book("wanted", cb) end)))
            local sections = get(function(cb) lying:sections(cb) end)
            assert.are.same({ "y" }, ids(sections[1].items))
        end)
    end)

    describe("downloaded file check", function()
        local dir

        local function write(name, data)
            local path = dir .. "/" .. name
            local f = assert(io.open(path, "wb"))
            f:write(data)
            f:close()
            return path
        end

        local function zip(name, files)
            local path = dir .. "/" .. name
            local arc = require("ffi/archiver").Writer:new{}
            assert(arc:open(path, "epub"))
            arc:setZipCompression("store")
            arc:addFileFromMemory("mimetype", "application/epub+zip")
            for __, file in ipairs(files) do
                arc:addFileFromMemory(file, "x")
            end
            arc:close()
            return path
        end

        setup(function()
            dir = require("datastorage"):getDataDir() .. "/filter-spec-files"
            require("util").makePath(dir)
        end)

        it("accepts a plain EPUB, even one with embedded-font obfuscation", function()
            assert.is_false(Filter.fileLooksProtected(zip("plain.epub", { "META-INF/container.xml" })))
            assert.is_false(Filter.fileLooksProtected(zip("fonts.epub", { "META-INF/encryption.xml" })))
        end)

        it("spots an LCP licence or an Adobe rights file inside an EPUB", function()
            assert.is_true(Filter.fileLooksProtected(zip("lcp.epub", { "META-INF/license.lcpl" })))
            assert.is_true(Filter.fileLooksProtected(zip("adobe.epub", { "META-INF/rights.xml" })))
        end)

        it("spots a download ticket that was sent instead of a book", function()
            assert.is_true(Filter.fileLooksProtected(write("book.acsm",
                '<fulfillmentToken xmlns="http://ns.adobe.com/adept"></fulfillmentToken>')))
            assert.is_true(Filter.fileLooksProtected(write("book.lcpl",
                '{"id":"x","provider":"https://example.com","encryption":{"profile":"p"}}')))
        end)

        it("leaves other files alone", function()
            assert.is_false(Filter.fileLooksProtected(write("book.pdf", "%PDF-1.4\n")))
            assert.is_false(Filter.fileLooksProtected(dir .. "/missing"))
        end)
    end)
end)
