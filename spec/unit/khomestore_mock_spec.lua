describe("khomestore mock provider", function()
    local DataStorage, DocumentRegistry, Mock, Provider, UIManager, lfs, util
    local dir
    local mock

    local function get(fn)
        local result, err, called
        fn(function(r, e) result, err, called = r, e, true end)
        assert.is_true(called, "the callback was not called")
        return result, err
    end

    local function oneSentence(err)
        assert.is_string(err)
        assert.is_truthy(err:match("^%u"), err)
        assert.is_truthy(err:match("[.!?]$"), err)
        assert.is_nil(err:find("\n", 1, true))
        assert.is_true(#err < 120)
    end

    local function request(id, name)
        return { book = mock.by_id[id], format = "EPUB", filename = name or (id .. ".epub.part") }
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomestore.koplugin/?.lua;" .. package.path
        DataStorage = require("datastorage")
        DocumentRegistry = require("document/documentregistry")
        Mock = require("khomestore_mock")
        Provider = require("khomestore_provider")
        UIManager = require("ui/uimanager")
        lfs = require("libs/libkoreader-lfs")
        util = require("util")
        dir = DataStorage:getDataDir() .. "/mock-spec"
        util.makePath(dir)
    end)

    before_each(function()
        mock = Mock:new{ latency = 0 }
    end)

    describe("catalog", function()
        it("has about forty valid books across eight categories", function()
            assert.are.equal(40, #mock.catalog)
            local categories = get(function(cb) mock:categories(cb) end)
            assert.are.equal(8, #categories)
            local known, used, seen = {}, {}, {}
            for __, c in ipairs(categories) do known[c.id] = true end
            for __, book in ipairs(mock.catalog) do
                local ok, why = Provider.validate(book)
                assert.is_true(ok, book.id .. ": " .. tostring(why))
                assert.is_nil(seen[book.id])
                seen[book.id] = true
                assert.is_nil(book.cover)
                assert.is_true(known[book.categories[1]])
                used[book.categories[1]] = true
                assert.are.equal("https://example.com/khome-mock-store/book/" .. book.id, book.url)
            end
            for id in pairs(known) do
                assert.is_true(used[id], "no books in " .. id)
            end
        end)

        it("offers featured, new and bestseller sections", function()
            local home = get(function(cb) mock:home(cb) end)
            for __, name in ipairs{ "featured", "new", "bestsellers" } do
                assert.is_true(#home[name] >= 6, name)
                for __, book in ipairs(home[name]) do
                    assert.is_true(Provider.validate(book))
                end
            end
            -- "new" is newest first
            for i = 2, #home.new do
                assert.is_true(home.new[i - 1].published >= home.new[i].published)
            end
        end)

        it("returns a full record by id", function()
            local book = get(function(cb) mock:book("mock-036", cb) end)
            assert.are.equal("The Adventures of Sherlock Holmes", book.title)
            assert.are.same({ "Arthur Conan Doyle" }, book.authors)
            assert.are.equal("$0.99", Provider.formatPrice(book.price))
            assert.is_string(book.blurb)
            local missing, err = get(function(cb) mock:book("nope", cb) end)
            assert.is_nil(missing)
            oneSentence(err)
        end)

        it("pages through a category", function()
            mock.page_size = 2
            local first = get(function(cb) mock:browse("mystery", 1, cb) end)
            assert.are.equal(2, #first.items)
            assert.is_true(first.has_more)
            local third = get(function(cb) mock:browse("mystery", 3, cb) end)
            assert.are.equal(1, #third.items)
            assert.is_false(third.has_more)
            local unknown, err = get(function(cb) mock:browse("gardening", 1, cb) end)
            assert.is_nil(unknown)
            oneSentence(err)
        end)
    end)

    describe("search", function()
        it("matches titles without regard to case", function()
            local result = get(function(cb) mock:search("LAMPLIGHTER", 1, cb) end)
            assert.are.equal(1, #result.items)
            assert.are.equal("mock-001", result.items[1].id)
        end)

        it("matches authors without regard to case", function()
            local result = get(function(cb) mock:search("ashcombe-lyle", 1, cb) end)
            assert.are.equal(2, #result.items)
            for __, book in ipairs(result.items) do
                assert.are.equal("Peregrine Ashcombe-Lyle", book.authors[1])
            end
        end)

        it("treats the query as plain text, not a pattern", function()
            local result = get(function(cb) mock:search("%a+", 1, cb) end)
            assert.are.equal(0, #result.items)
            result = get(function(cb) mock:search("moby-dick", 1, cb) end)
            assert.are.equal(1, #result.items)
        end)

        it("finds nothing for an empty query or a stranger", function()
            assert.are.equal(0, #get(function(cb) mock:search("", 1, cb) end).items)
            assert.are.equal(0, #get(function(cb) mock:search("   ", 1, cb) end).items)
            assert.are.equal(0, #get(function(cb) mock:search("zzzzqqq", 1, cb) end).items)
        end)

        it("pages through results without repeats or gaps", function()
            mock.page_size = 5
            local all = get(function(cb)
                local big = Mock:new{ latency = 0, page_size = 100 }
                big:search("the", 1, cb)
            end)
            assert.is_true(all.total > 10)
            assert.is_false(all.has_more)
            local seen, count, page, pages = {}, 0, 1, 0
            while true do
                local result = get(function(cb) mock:search("the", page, cb) end)
                assert.are.equal(page, result.page)
                assert.are.equal(all.total, result.total)
                assert.is_true(#result.items <= 5)
                for __, book in ipairs(result.items) do
                    assert.is_nil(seen[book.id])
                    seen[book.id] = true
                    count = count + 1
                    assert.are.equal(all.items[count].id, book.id)
                end
                pages = pages + 1
                if not result.has_more then break end
                assert.are.equal(5, #result.items)
                page = page + 1
            end
            assert.are.equal(all.total, count)
            assert.are.equal(math.ceil(all.total / 5), pages)
            -- Past the end: empty, and no more.
            local beyond = get(function(cb) mock:search("the", pages + 1, cb) end)
            assert.are.equal(0, #beyond.items)
            assert.is_false(beyond.has_more)
        end)
    end)

    describe("error injection", function()
        it("fails the next call with one plain sentence, then recovers", function()
            mock.fail_next = "offline"
            local result, err = get(function(cb) mock:search("the", 1, cb) end)
            assert.is_nil(result)
            assert.are.equal("You're offline. Connect to Wi-Fi and try again.", err)
            assert.is_nil(mock.fail_next)
            assert.is_truthy(get(function(cb) mock:search("the", 1, cb) end))
        end)

        it("can fail any kind of call", function()
            mock.signed_in = true
            local calls = {
                function(cb) mock:home(cb) end,
                function(cb) mock:categories(cb) end,
                function(cb) mock:browse("fiction", 1, cb) end,
                function(cb) mock:search("the", 1, cb) end,
                function(cb) mock:book("mock-001", cb) end,
                function(cb) mock:purchaseHandoff(mock.by_id["mock-001"], cb) end,
                function(cb) mock:signIn({ email = "reader@example.com", password = "x" }, cb) end,
                function(cb) mock:library(cb) end,
                function(cb) mock:download(request("mock-007"), dir, nil, cb) end,
            }
            for __, kind in ipairs{ "offline", "server", "session", "something-new" } do
                for i, fn in ipairs(calls) do
                    mock.fail_next = kind
                    local result, err = get(fn)
                    assert.is_nil(result, kind .. " call " .. i)
                    oneSentence(err)
                end
            end
            assert.is_nil(lfs.attributes(dir .. "/mock-007.epub.part", "mode"))
        end)
    end)

    describe("sign-in and purchases", function()
        it("accepts reader@example.com with any password", function()
            local result = get(function(cb) mock:signIn({ email = " Reader@Example.com ", password = "anything" }, cb) end)
            assert.are.equal("reader@example.com", result.account)
            assert.is_string(result.token)
            assert.is_nil(result.token:find("anything", 1, true))
            assert.is_true(mock.signed_in)
        end)

        it("turns away everyone else with one sentence", function()
            for __, credentials in ipairs{
                { email = "reader@example.com", password = "" },
                { email = "someone@example.com", password = "x" },
                { email = "reader@example.com" },
                {},
            } do
                local result, err = get(function(cb) mock:signIn(credentials, cb) end)
                assert.is_nil(result)
                oneSentence(err)
                assert.is_false(mock.signed_in)
            end
        end)

        it("lists purchases only when signed in", function()
            local result, err = get(function(cb) mock:library(cb) end)
            assert.is_nil(result)
            oneSentence(err)
            get(function(cb) mock:signIn({ email = "reader@example.com", password = "x" }, cb) end)
            local library = get(function(cb) mock:library(cb) end)
            assert.are.equal(6, #library)
            local protected = 0
            for __, item in ipairs(library) do
                assert.is_true(Provider.validate(item))
                assert.is_truthy(item.purchased:match("^%d%d%d%d%-%d%d%-%d%d$"))
                if not Provider.isDrmFree(item) then protected = protected + 1 end
            end
            assert.are.equal(2, protected)
            mock:signOut()
            assert.is_nil((get(function(cb) mock:library(cb) end)))
        end)

        it("takes back a saved session, but only its own", function()
            local session = get(function(cb) mock:signIn({ email = "reader@example.com", password = "x" }, cb) end)
            local later = Mock:new{ latency = 0 }
            assert.is_false(later:restoreSession({ token = "from-somewhere-else" }))
            assert.is_false(later.signed_in)
            assert.is_true(later:restoreSession(session))
            assert.is_true(later.signed_in)
        end)

        it("points the buy link at example.com", function()
            local handoff = get(function(cb) mock:purchaseHandoff(mock.by_id["mock-011"], cb) end)
            assert.are.equal("https://example.com/khome-mock-store/book/mock-011", handoff.url)
            oneSentence(handoff.note)
        end)
    end)

    describe("download", function()
        before_each(function()
            mock.signed_in = true
        end)

        it("writes a structurally valid EPUB: a zip with the mimetype first, stored", function()
            local progress = {}
            local result = get(function(cb)
                mock:download(request("mock-007"), dir, function(f) table.insert(progress, f) end, cb)
            end)
            assert.are.equal(dir .. "/mock-007.epub.part", result.path)
            assert.are.equal(0, progress[1])
            assert.are.equal(1, progress[#progress])
            for i = 2, #progress do
                assert.is_true(progress[i] > progress[i - 1])
            end
            local f = assert(io.open(result.path, "rb"))
            local data = f:read("*a")
            f:close()
            assert.are.equal("PK\3\4", data:sub(1, 4))
            -- Local file header: compression method at 8, name length at 26, extra length at 28.
            assert.are.equal(0, data:byte(9) + data:byte(10) * 256)
            local name_len = data:byte(27) + data:byte(28) * 256
            local extra_len = data:byte(29) + data:byte(30) * 256
            assert.are.equal("mimetype", data:sub(31, 30 + name_len))
            local start = 31 + name_len + extra_len
            assert.are.equal("application/epub+zip", data:sub(start, start + 19))
            -- The checksum the "shop" reports is the checksum of the file.
            assert.are.equal(require("ffi/sha2").sha256(data), result.sha256)
        end)

        it("writes an EPUB that KOReader can open", function()
            local result = get(function(cb) mock:download(request("mock-034", "open-me.epub"), dir, nil, cb) end)
            assert.is_true(DocumentRegistry:hasProvider(result.path))
            local doc = DocumentRegistry:openDocument(result.path)
            assert.is_truthy(doc)
            assert.is_true(doc:loadDocument())
            local props = doc:getProps()
            assert.are.equal("Pride and Prejudice", props.title)
            assert.are.equal("Jane Austen", props.authors)
            assert.are.equal("en", props.language)
            doc:render()
            assert.is_true(doc:getPageCount() >= 1)
            local toc = doc:getToc()
            assert.are.equal(2, #toc)
            assert.are.equal("Chapter 1", toc[2].title)
            doc:close()
        end)

        it("escapes awkward characters in titles", function()
            local path = dir .. "/escaped.epub"
            assert.is_true(Mock.buildEpub(path, {
                id = "x&y", title = "Salt & <Sail> \"Silver\"", authors = { "A & B" }, blurb = "1 < 2",
            }))
            local doc = DocumentRegistry:openDocument(path)
            assert.is_truthy(doc)
            assert.is_true(doc:loadDocument(false))
            local props = doc:getProps()
            assert.are.equal("Salt & <Sail> \"Silver\"", props.title)
            assert.are.equal("A & B", props.authors)
            doc:close()
        end)

        it("refuses when signed out, for books not bought, and for protected books", function()
            local cases = {
                { "mock-003", "a purchase with LCP" },
                { "mock-013", "a purchase with Adobe DRM" },
                { "mock-001", "not bought" },
            }
            for __, case in ipairs(cases) do
                local name = case[1] .. "-refused.epub.part"
                local result, err = get(function(cb) mock:download(request(case[1], name), dir, nil, cb) end)
                assert.is_nil(result, case[2])
                oneSentence(err)
                assert.is_nil(lfs.attributes(dir .. "/" .. name, "mode"))
            end
            mock:signOut()
            local result, err = get(function(cb) mock:download(request("mock-007", "signed-out.part"), dir, nil, cb) end)
            assert.is_nil(result)
            oneSentence(err)
            assert.is_nil(lfs.attributes(dir .. "/signed-out.part", "mode"))
        end)

        it("can deliver a damaged file on request", function()
            mock.corrupt_next_download = true
            local result = get(function(cb) mock:download(request("mock-014", "damaged.part"), dir, nil, cb) end)
            local f = assert(io.open(result.path, "rb"))
            local data = f:read("*a")
            f:close()
            assert.are_not.equal(require("ffi/sha2").sha256(data), result.sha256)
            assert.is_nil(mock.corrupt_next_download)
        end)

        it("makes a new purchase downloadable", function()
            assert.is_true(mock:addPurchase("mock-001"))
            assert.is_false(mock:addPurchase("nope"))
            local result = get(function(cb) mock:download(request("mock-001", "new.part"), dir, nil, cb) end)
            assert.is_truthy(result)
        end)
    end)

    describe("with latency", function()
        local function pump(done)
            -- Run the scheduled tasks as if their time had come, one round at a time
            -- (a task may schedule the next one).
            for __ = 1, 50 do
                if done() then return end
                UIManager:shiftScheduledTasksBy(-1e9)
                UIManager:_checkTasks()
            end
        end

        it("answers later, through the UI manager's scheduler", function()
            local slow = Mock:new{ latency = 0.5 }
            local result
            slow:search("lamplighter", 1, function(r) result = r end)
            assert.is_nil(result)
            pump(function() return result ~= nil end)
            assert.are.equal(1, #result.items)
        end)

        it("reports download progress step by step", function()
            local slow = Mock:new{ latency = 0.5 }
            slow.signed_in = true
            local progress, result = {}
            slow:download({ book = slow.by_id["mock-007"], format = "EPUB", filename = "slow.part" }, dir,
                function(f) table.insert(progress, f) end,
                function(r) result = r end)
            assert.are.same({ 0 }, progress)
            assert.is_nil(result)
            assert.is_nil(lfs.attributes(dir .. "/slow.part", "mode"))
            pump(function() return result ~= nil end)
            assert.are.same({ 0, 0.25, 0.5, 0.75, 1 }, progress)
            assert.are.equal("file", lfs.attributes(result.path, "mode"))
        end)
    end)
end)
