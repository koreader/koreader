describe("khomestore facade", function()
    local DataStorage, DocumentRegistry, Mock, Provider, Secrets, Store, UIManager, ffiUtil, lfs, util
    local root, library
    local mock, store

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
    end

    local function listDir(path)
        local names = {}
        for entry in lfs.dir(path) do
            if entry ~= "." and entry ~= ".." then table.insert(names, entry) end
        end
        table.sort(names)
        return names
    end

    local function readFile(path)
        local f = assert(io.open(path, "rb"))
        local data = f:read("*a")
        f:close()
        return data
    end

    -- Runs scheduled tasks as if their time had come, one round at a time (a task may
    -- schedule the next one), until `done()` says so.
    local function pump(done)
        for __ = 1, 50 do
            if done() then return end
            UIManager:shiftScheduledTasksBy(-1e9)
            UIManager:_checkTasks()
        end
    end

    local function signIn(s)
        return get(function(cb) (s or store):signIn({ email = "reader@example.com", password = "hunter2-secret" }, cb) end)
    end

    local function purchase(id)
        local lib = get(function(cb) store:myBooks(cb) end)
        for __, book in ipairs(lib.items) do
            if book.id == id then return book end
        end
        error("not a readable purchase: " .. id)
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomestore.koplugin/?.lua;" .. package.path
        DataStorage = require("datastorage")
        DocumentRegistry = require("document/documentregistry")
        Mock = require("khomestore_mock")
        Provider = require("khomestore_provider")
        Secrets = require("khomestore_secrets")
        Store = require("khomestore_store")
        UIManager = require("ui/uimanager")
        ffiUtil = require("ffi/util")
        lfs = require("libs/libkoreader-lfs")
        util = require("util")
        root = DataStorage:getDataDir() .. "/store-spec"
        Secrets.file = root .. "/session"
    end)

    teardown(function()
        Secrets.clear()
        Secrets.file = nil
        G_reader_settings:delSetting("khome_store_provider")
        G_reader_settings:delSetting("khome_store_downloads")
        G_reader_settings:delSetting("khome_store_partial")
    end)

    before_each(function()
        ffiUtil.purgeDir(root)
        library = root .. "/library"
        util.makePath(library)
        G_reader_settings:delSetting("khome_store_provider")
        G_reader_settings:delSetting("khome_store_downloads")
        G_reader_settings:delSetting("khome_store_partial")
        mock = Mock:new{ latency = 0 }
        store = Store:new{ provider_instance = mock, library_dir = library }
    end)

    describe("choosing a provider", function()
        it("uses the curated picks by default", function()
            assert.are.equal("curated", Store:new():providerId())
        end)

        it("uses the setting when there is one", function()
            G_reader_settings:saveSetting("khome_store_provider", "ebookscom")
            assert.are.equal("ebookscom", Store:new():providerId())
            G_reader_settings:saveSetting("khome_store_provider", "mock")
            assert.are.equal("mock", Store:new():providerId())
            G_reader_settings:saveSetting("khome_store_provider", "no-such-store")
            assert.are.equal("curated", Store:new():providerId())
        end)

        it("uses the demo store when KHOME_STORE_MOCK=1 and nothing is set", function()
            local getenv = os.getenv
            os.getenv = function(name) -- luacheck: ignore
                if name == "KHOME_STORE_MOCK" then return "1" end
                return getenv(name)
            end
            local ok, id = pcall(function() return Store:new():providerId() end)
            G_reader_settings:saveSetting("khome_store_provider", "curated")
            local ok2, id2 = pcall(function() return Store:new():providerId() end)
            os.getenv = getenv -- luacheck: ignore
            assert.is_true(ok and ok2)
            assert.are.equal("mock", id)
            assert.are.equal("curated", id2)
        end)

        it("reports what the provider can do", function()
            local caps = store:capabilities()
            for __, name in ipairs{ "search", "browse", "library", "download", "purchase_handoff", "sign_in" } do
                assert.is_true(caps[name], name)
            end
            local stub = Store:new{ provider = "ebookscom" }
            for name, enabled in pairs(stub:capabilities()) do
                assert.is_false(enabled, name)
            end
            assert.are.equal("Demo store", store:providerName())
        end)

        it("remembers a switch", function()
            local s = Store:new()
            assert.is_true(s:setProvider("mock"))
            assert.are.equal("mock", G_reader_settings:readSetting("khome_store_provider"))
            assert.are.equal("mock", Store:new():providerId())
        end)
    end)

    describe("front page", function()
        it("lists the non-empty sections in order, with titles", function()
            local sections = get(function(cb) store:sections(cb) end)
            assert.are.equal(3, #sections)
            assert.are.same({ "featured", "new", "bestsellers" },
                { sections[1].id, sections[2].id, sections[3].id })
            assert.are.same({ "Featured", "New", "Bestsellers" },
                { sections[1].title, sections[2].title, sections[3].title })
        end)

        it("remembers the front page and categories until the TTL runs out", function()
            local clock = 1000
            local timed = Store:new{ provider_instance = mock, cache_ttl = 60, now = function() return clock end }
            local home_calls, category_calls = 0, 0
            local home, categories = mock.home, mock.categories
            mock.home = function(...) home_calls = home_calls + 1 return home(...) end
            mock.categories = function(...) category_calls = category_calls + 1 return categories(...) end

            local first = get(function(cb) timed:sections(cb) end)
            get(function(cb) timed:categories(cb) end)
            clock = clock + 59
            assert.are.equal(first, (get(function(cb) timed:sections(cb) end)))
            get(function(cb) timed:categories(cb) end)
            assert.are.equal(1, home_calls)
            assert.are.equal(1, category_calls)

            clock = clock + 2
            get(function(cb) timed:sections(cb) end)
            get(function(cb) timed:categories(cb) end)
            assert.are.equal(2, home_calls)
            assert.are.equal(2, category_calls)

            timed:refresh()
            get(function(cb) timed:sections(cb) end)
            assert.are.equal(3, home_calls)
        end)

        it("does not remember a failure", function()
            mock.fail_next = "offline"
            local result, err = get(function(cb) store:sections(cb) end)
            assert.is_nil(result)
            assert.are.equal("You're offline. Connect to Wi-Fi and try again.", err)
            assert.is_truthy(get(function(cb) store:sections(cb) end))
        end)

        it("gives an empty front page for the empty curated list, not an error", function()
            local curated = Store:new{ provider = "curated" }
            local sections, err = get(function(cb) curated:sections(cb) end)
            assert.is_nil(err)
            assert.are.same({}, sections)
        end)
    end)

    describe("search and browse", function()
        it("skips pages that are empty after filtering", function()
            -- mock-003 and mock-005 (both protected) sit together in "fiction".
            mock.page_size = 1
            local seen, pages, page = {}, {}, 1
            while page do
                local result = get(function(cb) store:browse("fiction", page, cb) end)
                table.insert(pages, result.page)
                for __, book in ipairs(result.items) do
                    table.insert(seen, book.id)
                end
                page = result.next_page
            end
            assert.are.same({ "mock-001", "mock-002", "mock-004" }, seen)
            -- Page 3 held only a hidden book, so the third answer is page 4. The last
            -- page (5) is hidden too: it comes back empty, with nothing after it.
            assert.are.same({ 1, 2, 4, 5 }, pages)
        end)

        it("answers an empty query without asking the provider", function()
            mock.fail_next = "offline"
            local result = get(function(cb) store:search("  ", 1, cb) end)
            assert.are.same({}, result.items)
            assert.is_false(result.has_more)
            assert.are.equal("offline", mock.fail_next)
            mock.fail_next = nil
        end)

        it("passes errors on as one sentence", function()
            for __, kind in ipairs{ "offline", "server" } do
                mock.fail_next = kind
                local result, err = get(function(cb) store:search("the", 1, cb) end)
                assert.is_nil(result)
                oneSentence(err)
            end
            local result, err = get(function(cb) store:browse(nil, 1, cb) end)
            assert.is_nil(result)
            oneSentence(err)
        end)
    end)

    describe("a misbehaving provider", function()
        it("can't crash the caller, call back twice, or pass on a missing error", function()
            local Broken = Provider:extend{ id = "broken" }
            function Broken:home() error("boom") end
            function Broken:categories(callback)
                callback({ { id = "a", title = "A" }, "junk", { id = 1, title = "B" } })
                callback(nil, "second answer")
            end
            function Broken:book(id, callback) callback(nil, nil) end
            function Broken:search(query, page, callback) callback("not a table") end
            local broken = Store:new{ provider_instance = Broken:new() }

            local result, err = get(function(cb) broken:sections(cb) end)
            assert.is_nil(result)
            oneSentence(err)

            local calls = 0
            broken:categories(function(list)
                calls = calls + 1
                assert.are.same({ { id = "a", title = "A" } }, list)
            end)
            assert.are.equal(1, calls)

            result, err = get(function(cb) broken:book("x", cb) end)
            assert.is_nil(result)
            oneSentence(err)

            result = get(function(cb) broken:search("x", 1, cb) end)
            assert.are.same({}, result.items)
        end)

        it("does not hide the caller's own errors", function()
            assert.has_error(function()
                store:sections(function() error("a bug in the UI") end)
            end)
        end)

        it("drops an answer that arrives after the provider was switched", function()
            local slow = Mock:new{ latency = 0.5 }
            local switching = Store:new{ provider_instance = slow, provider = "mock" }
            local result, err, called
            switching:book("mock-001", function(r, e) result, err, called = r, e, true end)
            assert.is_nil(called)
            assert.is_true(switching:setProvider("curated"))
            pump(function() return called end)
            assert.is_true(called)
            assert.is_nil(result)
            oneSentence(err)
        end)
    end)

    describe("buying", function()
        it("gives an https link and a note for the QR code", function()
            local book = get(function(cb) store:book("mock-011", cb) end)
            local link = get(function(cb) store:buyLink(book, cb) end)
            assert.are.equal("https://example.com/khome-mock-store/book/mock-011", link.url)
            oneSentence(link.note)
        end)

        it("refuses a link that is not https", function()
            mock.purchaseHandoff = function(_, book, callback)
                callback({ url = "http://example.com/insecure" })
            end
            local result, err = get(function(cb) store:buyLink({ id = "mock-011" }, cb) end)
            assert.is_nil(result)
            oneSentence(err)
        end)

        it("never asks the provider for a link to a protected book", function()
            local asked = false
            mock.purchaseHandoff = function() asked = true end
            local result, err = get(function(cb) store:buyLink({ id = "mock-005" }, cb) end)
            assert.is_nil(result)
            oneSentence(err)
            assert.is_false(asked)
        end)
    end)

    describe("signing in", function()
        it("signs in, remembers the session with mode 600, and never stores the password", function()
            assert.is_false(store:isSignedIn())
            assert.is_nil(store:account())
            local result = signIn()
            assert.are.equal("reader@example.com", result.account)
            assert.is_true(result.remembered)
            assert.is_nil(result.token)
            assert.is_true(store:isSignedIn())
            assert.are.equal("reader@example.com", store:account())

            assert.are.equal("rw-------", lfs.attributes(Secrets.file, "permissions"))
            local saved = readFile(Secrets.file)
            assert.is_nil(saved:find("hunter2", 1, true))
            assert.is_truthy(saved:find("mock-session-", 1, true))
        end)

        it("picks the session up again after a restart", function()
            signIn()
            local restarted = Store:new{ provider_instance = Mock:new{ latency = 0 }, library_dir = library }
            assert.is_true(restarted:isSignedIn())
            assert.are.equal("reader@example.com", restarted:account())
            assert.are.equal(4, #get(function(cb) restarted:myBooks(cb) end).items)
        end)

        it("does not hand one provider's session to another", function()
            signIn()
            local other = Store:new{ provider = "curated" }
            assert.is_false(other:isSignedIn())
        end)

        it("forgets everything on sign-out", function()
            signIn()
            store:signOut()
            assert.is_false(store:isSignedIn())
            assert.is_nil(lfs.attributes(Secrets.file, "mode"))
            local result, err = get(function(cb) store:myBooks(cb) end)
            assert.is_nil(result)
            oneSentence(err)
            local restarted = Store:new{ provider_instance = Mock:new{ latency = 0 } }
            assert.is_false(restarted:isSignedIn())
        end)

        it("asks for both fields and reports a wrong password in one sentence", function()
            for __, credentials in ipairs{ {}, { email = "reader@example.com" }, { email = " ", password = "x" } } do
                local result, err = get(function(cb) store:signIn(credentials, cb) end)
                assert.is_nil(result)
                assert.are.equal("Enter your email and password.", err)
            end
            local result, err = get(function(cb) store:signIn({ email = "who@example.com", password = "x" }, cb) end)
            assert.is_nil(result)
            oneSentence(err)
            assert.is_false(store:isSignedIn())
            assert.is_nil(lfs.attributes(Secrets.file, "mode"))
        end)
    end)

    describe("download", function()
        local events

        before_each(function()
            events = {}
            stub(UIManager, "broadcastEvent", function(_, event)
                table.insert(events, event)
            end)
            signIn()
        end)

        after_each(function()
            UIManager.broadcastEvent:revert()
        end)

        it("puts a readable book in the library and announces it", function()
            local book = purchase("mock-034")
            assert.is_nil(store:localPath(book))
            local progress = {}
            local result = get(function(cb)
                store:download(book, function(f) table.insert(progress, f) end, cb)
            end)
            assert.are.equal(library .. "/Pride and Prejudice - Jane Austen.epub", result.path)
            assert.are.equal("EPUB", result.format)
            assert.are.same({ "Pride and Prejudice - Jane Austen.epub" }, listDir(library))
            assert.are.equal(0, progress[1])
            assert.are.equal(1, progress[#progress])
            assert.are.equal(result.path, store:localPath(book))

            assert.are.equal(1, #events)
            assert.are.equal("onKhomeLibraryChanged", events[1].handler)
            assert.are.equal(result.path, events[1].args[1])

            local doc = DocumentRegistry:openDocument(result.path)
            assert.is_truthy(doc)
            assert.is_true(doc:loadDocument(false))
            assert.are.equal("Pride and Prejudice", doc:getProps().title)
            doc:close()
        end)

        it("downloads into the reader's library folder by default", function()
            local home = root .. "/home"
            util.makePath(home)
            G_reader_settings:saveSetting("home_dir", home)
            local default = Store:new{ provider_instance = mock }
            local dir = default:libraryDir()
            G_reader_settings:delSetting("home_dir")
            assert.are.equal(home, dir)
            assert.are.equal(require("device").home_dir, default:libraryDir())
        end)

        it("never overwrites a file that is already there", function()
            local book = purchase("mock-034")
            local taken = library .. "/Pride and Prejudice - Jane Austen.epub"
            local f = assert(io.open(taken, "wb"))
            f:write("the reader's own copy")
            f:close()

            local result = get(function(cb) store:download(book, nil, cb) end)
            assert.are.equal(library .. "/Pride and Prejudice - Jane Austen (2).epub", result.path)
            assert.are.equal("the reader's own copy", readFile(taken))
            assert.are.same({
                "Pride and Prejudice - Jane Austen (2).epub",
                "Pride and Prejudice - Jane Austen.epub",
            }, listDir(library))
        end)

        it("does not download the same book twice", function()
            local book = purchase("mock-007")
            local first = get(function(cb) store:download(book, nil, cb) end)
            local before = readFile(first.path)
            local second, err = get(function(cb) store:download(book, nil, cb) end)
            assert.is_nil(second)
            assert.are.equal("This book is already in your library.", err)
            assert.are.equal(1, #listDir(library))
            assert.are.equal(before, readFile(first.path))
            assert.are.equal(1, #events)

            -- Once the reader deletes the file, it can be downloaded again.
            os.remove(first.path)
            assert.is_nil(store:localPath(book))
            assert.is_truthy(get(function(cb) store:download(book, nil, cb) end))
        end)

        it("deletes the file when the sha256 does not match", function()
            local book = purchase("mock-014")
            mock.corrupt_next_download = true
            local result, err = get(function(cb) store:download(book, nil, cb) end)
            assert.is_nil(result)
            assert.are.equal("The download was damaged, so it was removed. Please try again.", err)
            assert.are.same({}, listDir(library))
            assert.is_nil(store:localPath(book))
            assert.are.equal(0, #events)

            -- The next, undamaged attempt works.
            assert.is_truthy(get(function(cb) store:download(book, nil, cb) end))
            assert.are.equal(1, #listDir(library))
        end)

        it("checks the sha256 given in the book record too", function()
            local book = purchase("mock-014")
            local download = mock.download
            mock.download = function(self, item, dir, progress_cb, callback)
                download(self, item, dir, progress_cb, function(result, err)
                    if result then result.sha256 = nil end
                    callback(result, err)
                end)
            end
            Provider.formatEntry(book, "EPUB").sha256 = string.rep("0", 64)
            local result, err = get(function(cb) store:download(book, nil, cb) end)
            Provider.formatEntry(book, "EPUB").sha256 = nil
            assert.is_nil(result)
            assert.are.equal("The download was damaged, so it was removed. Please try again.", err)
            assert.are.same({}, listDir(library))
        end)

        it("deletes a file that turns out to be copy-protected", function()
            local book = purchase("mock-014")
            mock.download = function(_, item, dir, progress_cb, callback)
                local path = dir .. "/" .. item.filename
                local arc = require("ffi/archiver").Writer:new{}
                arc:open(path, "epub")
                arc:setZipCompression("store")
                arc:addFileFromMemory("mimetype", "application/epub+zip")
                arc:addFileFromMemory("META-INF/license.lcpl", "{}")
                arc:close()
                callback({ path = path })
            end
            local result, err = get(function(cb) store:download(book, nil, cb) end)
            assert.is_nil(result)
            assert.are.equal("This book uses copy protection and can't be read here.", err)
            assert.are.same({}, listDir(library))
        end)

        it("cleans up after a failed download and after a provider that writes elsewhere", function()
            local book = purchase("mock-014")
            mock.fail_next = "offline"
            local result, err = get(function(cb) store:download(book, nil, cb) end)
            assert.is_nil(result)
            assert.are.equal("You're offline. Connect to Wi-Fi and try again.", err)
            assert.are.same({}, listDir(library))

            local stray = root .. "/stray.epub"
            mock.download = function(_, item, dir, progress_cb, callback)
                local f = assert(io.open(stray, "wb"))
                f:write("x")
                f:close()
                callback({ path = stray })
            end
            result, err = get(function(cb) store:download(book, nil, cb) end)
            assert.is_nil(result)
            oneSentence(err)
            assert.are.same({}, listDir(library))
            -- The facade only ever deletes its own temporary file.
            assert.are.equal("file", lfs.attributes(stray, "mode"))
        end)

        it("writes to a .part file first and renames it when done", function()
            local book = purchase("mock-034")
            local seen_name, seen_dir, during
            local download = mock.download
            mock.download = function(self, item, dir, progress_cb, callback)
                seen_name, seen_dir = item.filename, dir
                download(self, item, dir, progress_cb, function(result, err)
                    during = listDir(library)
                    callback(result, err)
                end)
            end
            local result = get(function(cb) store:download(book, nil, cb) end)
            assert.are.equal(library, seen_dir)
            assert.are.equal("Pride and Prejudice - Jane Austen.epub.part", seen_name)
            assert.are.same({ "Pride and Prejudice - Jane Austen.epub.part" }, during)
            assert.are.same({ "Pride and Prejudice - Jane Austen.epub" }, listDir(library))
            assert.is_truthy(result)
        end)

        it("clears up after an interrupted download, but only its own leftovers", function()
            local book = purchase("mock-034")
            -- khome is closed in the middle of a download: the provider never answers.
            local download = mock.download
            mock.download = function(_, item, dir)
                local f = assert(io.open(dir .. "/" .. item.filename, "wb"))
                f:write("half a book")
                f:close()
            end
            store:download(book, nil, function() end)
            mock.download = download
            local ours = "Pride and Prejudice - Jane Austen.epub.part"
            assert.are.same({ ours }, listDir(library))
            -- Somebody else's file that merely looks like one of ours.
            local theirs = library .. "/The Dragon Who Kept Bees - Wilhelmina Tuckfield-Raye.epub.part"
            local f = assert(io.open(theirs, "wb"))
            f:write("not ours")
            f:close()

            -- After a restart:
            package.loaded["khomestore_store"] = nil
            local Restarted = require("khomestore_store")
            package.loaded["khomestore_store"] = Store
            local again = Restarted:new{ provider_instance = mock, library_dir = library }
            get(function(cb) again:myBooks(cb) end)
            local result = get(function(cb) again:download(book, nil, cb) end)
            assert.are.equal(library .. "/Pride and Prejudice - Jane Austen.epub", result.path)
            local other = get(function(cb) again:download({ id = "mock-014" }, nil, cb) end)
            assert.are.equal(library .. "/The Dragon Who Kept Bees - Wilhelmina Tuckfield-Raye (2).epub", other.path)
            assert.are.equal("not ours", readFile(theirs))
            assert.are.same({
                "Pride and Prejudice - Jane Austen.epub",
                "The Dragon Who Kept Bees - Wilhelmina Tuckfield-Raye (2).epub",
                "The Dragon Who Kept Bees - Wilhelmina Tuckfield-Raye.epub.part",
            }, listDir(library))
            assert.is_nil(G_reader_settings:readSetting("khome_store_partial"))
        end)

        it("refuses a second download of the same book while the first is running", function()
            local slow = Mock:new{ latency = 0.5 }
            local busy = Store:new{ provider_instance = slow, library_dir = library }
            local signed
            busy:signIn({ email = "reader@example.com", password = "x" }, function(r) signed = r end)
            local lib, first, second_err
            pump(function() return signed end)
            busy:myBooks(function(r) lib = r end)
            pump(function() return lib end)
            local book = lib.items[1]
            busy:download(book, nil, function(r) first = r end)
            busy:download(book, nil, function(_, e) second_err = e end)
            pump(function() return first end)
            assert.are.equal("This book is already downloading.", second_err)
            assert.is_truthy(first)
            assert.are.equal(1, #listDir(library))
        end)

        it("asks for sign-in first and refuses books that were not bought", function()
            local book = purchase("mock-034")
            store:signOut()
            local result, err = get(function(cb) store:download(book, nil, cb) end)
            assert.is_nil(result)
            oneSentence(err)

            signIn()
            local not_bought = get(function(cb) store:book("mock-001", cb) end)
            result, err = get(function(cb) store:download(not_bought, nil, cb) end)
            assert.is_nil(result)
            oneSentence(err)
            assert.are.same({}, listDir(library))
        end)

        it("says so when the library folder can't be used", function()
            local blocked = root .. "/a-file"
            local f = assert(io.open(blocked, "wb"))
            f:write("x")
            f:close()
            local lost = Store:new{ provider_instance = mock, library_dir = blocked .. "/library" }
            get(function(cb) lost:myBooks(cb) end)
            local result, err = get(function(cb) lost:download({ id = "mock-034" }, nil, cb) end)
            assert.is_nil(result)
            oneSentence(err)
        end)

        it("makes a safe file name from an awkward title", function()
            assert.is_true(mock:addPurchase("mock-020"))
            local book = purchase("mock-020")
            local result = get(function(cb) store:download(book, nil, cb) end)
            local name = result.path:sub(#library + 2)
            assert.is_nil(name:find("/", 1, true))
            assert.is_truthy(name:match("^Salt, Sail and Silver.*Lucan Abernathy%-Shah%.epub$"))
            assert.are.equal("file", lfs.attributes(result.path, "mode"))
        end)
    end)

    it("offers the free catalogs", function()
        local catalogs = store:opdsCatalogs()
        assert.is_true(#catalogs >= 2)
        for __, catalog in ipairs(catalogs) do
            assert.is_string(catalog.title)
            assert.is_string(catalog.description)
            assert.is_truthy(catalog.url:match("^https://"))
            assert.is_boolean(catalog.needs_login)
        end
    end)
end)
