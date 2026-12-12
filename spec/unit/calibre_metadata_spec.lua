describe("CalibreMetadata wireless connect", function()
    local CalibreMetadata
    local lfs
    local util
    local rapidjson
    local original_package_path
    local original_loaded = {}
    local tmp_root

    local function touch(path, content)
        util.makePath(path:match("^(.*)/[^/]*$"))
        local f = assert(io.open(path, "wb"))
        f:write(content or "x")
        f:close()
    end

    local function basename(path)
        return path and path:match("([^/]*)$")
    end

    local function newLibrary()
        local dir = tmp_root .. "/lib" .. tostring(math.random(1, 1e9))
        util.makePath(dir)
        return dir
    end

    local function isoUTC(path)
        return os.date("!%FT%T.000000+00:00", lfs.attributes(path, "modification"))
    end

    local function findBook(lpath)
        for _, book in ipairs(CalibreMetadata.books) do
            if book.lpath == lpath then return book end
        end
    end

    setup(function()
        require("commonrequire")
        lfs = require("libs/libkoreader-lfs")
        util = require("util")
        rapidjson = require("rapidjson")
        original_package_path = package.path
        for _, name in ipairs({ "extensions", "metadata" }) do
            original_loaded[name] = package.loaded[name]
            package.loaded[name] = nil
        end
        package.path = "plugins/calibre.koplugin/?.lua;" .. original_package_path
        CalibreMetadata = dofile("plugins/calibre.koplugin/metadata.lua")
        tmp_root = os.tmpname()
        os.remove(tmp_root)
        util.makePath(tmp_root)
    end)

    teardown(function()
        package.path = original_package_path
        for name, mod in pairs(original_loaded) do
            package.loaded[name] = mod
        end
        if tmp_root then
            require("ffi/util").purgeDir(tmp_root)
        end
    end)

    before_each(function()
        CalibreMetadata:clean()
        -- leave the scope setting and home_dir unset: the scan folder is inbox_dir
        G_reader_settings:delSetting("calibre_wireless_scan_home_only")
        G_reader_settings:delSetting("home_dir")
    end)

    it("empty folder uses visible calibre file names", function()
        local dir = newLibrary()
        CalibreMetadata:init(dir)
        assert.are.equal("metadata.calibre", basename(CalibreMetadata.metadata))
        assert.are.equal("driveinfo.calibre", basename(CalibreMetadata.driveinfo))
    end)

    after_each(function()
        G_reader_settings:delSetting("calibre_wireless_scan_home_only")
        G_reader_settings:delSetting("home_dir")
    end)

    local function lpaths()
        local list = {}
        for _, book in ipairs(CalibreMetadata.books) do table.insert(list, book.lpath) end
        table.sort(list)
        return list
    end

    it("unlisted ebooks get a stub entry", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub", "aaaa")
        touch(dir .. "/sub/b.pdf", "bbbbbb")
        CalibreMetadata:init(dir)

        assert.are.same({ "a.epub", "sub/b.pdf" }, lpaths())
        local a, b = findBook("a.epub"), findBook("sub/b.pdf")
        assert.are.equal(4, a.size)
        assert.are.equal(6, b.size)
        assert.are.equal("a", a.title)
        assert.are.equal("b", b.title)
        assert.are.equal(isoUTC(dir .. "/a.epub"), a.last_modified)
        assert.are.equal(isoUTC(dir .. "/sub/b.pdf"), b.last_modified)
        local allowed = {
            _stub_ = true, uuid = true, lpath = true, last_modified = true, size = true, title = true,
            authors = true, author_sort = true, tags = true, series = true, series_index = true,
        }
        for _, book in ipairs({ a, b }) do
            assert.is_truthy(book.uuid:match("^[%x%-]+$"))
            assert.are.equal(book.uuid:lower(), book.uuid)
            assert.are.same({ "Unknown" }, book.authors)
            assert.are.equal("Unknown", book.author_sort)
            assert.are.same({}, book.tags)
            for k in pairs(book) do
                assert.is_true(allowed[k], "unexpected field " .. tostring(k))
            end
        end
        assert.are_not.equal(a.uuid, b.uuid)

        -- authors and tags are saved as JSON arrays, not objects
        local f = assert(io.open(dir .. "/metadata.calibre", "rb"))
        local raw = f:read("*a")
        f:close()
        assert.is_truthy(raw:find('"authors"%s*:%s*%[%s*"Unknown"%s*%]'))
        assert.is_truthy(raw:find('"author_sort"%s*:%s*"Unknown"'))
        assert.is_truthy(raw:find('"tags"%s*:%s*%[%s*%]'))
        assert.are.equal(2, #rapidjson.load_calibre(dir .. "/metadata.calibre"))
    end)

    it("stubs keep their marker on reload and lose it when calibre sends real metadata", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub")
        CalibreMetadata:init(dir)
        assert.is_true(findBook("a.epub")._stub_)
        assert.is_truthy(lfs.attributes(dir .. "/.stubs.koreader"))
        local uuid = findBook("a.epub").uuid

        CalibreMetadata:clean()
        CalibreMetadata:init(dir)
        assert.is_true(findBook("a.epub")._stub_)
        assert.are.equal(uuid, findBook("a.epub").uuid)

        -- what calibre sends back after reading the file
        assert.is_true(CalibreMetadata:updateBook({
            uuid = uuid, lpath = "a.epub", title = "Real", authors = { "Someone" },
        }))
        assert.is_nil(findBook("a.epub")._stub_)
        assert.are.equal("Real", findBook("a.epub").title)

        CalibreMetadata:saveBookList()
        assert.is_nil(lfs.attributes(dir .. "/.stubs.koreader"))
        CalibreMetadata:clean()
        CalibreMetadata:init(dir)
        assert.is_nil(findBook("a.epub")._stub_)
        assert.are.equal("Real", findBook("a.epub").title)
    end)

    it("uses the title and authors KOReader already knows, and only stubs the others", function()
        local FileManager = require("apps/filemanager/filemanager")
        local original = FileManager.instance
        local dir = newLibrary()
        touch(dir .. "/known.epub")
        touch(dir .. "/title_only.pdf")
        touch(dir .. "/unknown.epub")
        touch(dir .. "/ampersand.pdf")
        local props = {
            [dir .. "/ampersand.pdf"] = { title = "Anthology", authors = "Author A & Author B &  Author C" },
            [dir .. "/known.epub"] = { title = "Known Title", authors = "Author One\nAuthor Two" },
            [dir .. "/title_only.pdf"] = { title = "Only A Title" },
            [dir .. "/unknown.epub"] = { title = nil, display_title = "unknown" },
        }
        local opened
        FileManager.instance = { bookinfo = {
            getDocProps = function(_, file, book_props, no_open_document)
                opened = opened or not no_open_document
                return props[file]
            end,
        } }
        local ok, err = pcall(CalibreMetadata.init, CalibreMetadata, dir)
        FileManager.instance = original
        assert.is_true(ok, err)
        assert.is_falsy(opened)

        local known, title_only, unknown = findBook("known.epub"), findBook("title_only.pdf"), findBook("unknown.epub")
        assert.is_nil(known._stub_)
        assert.are.equal("Known Title", known.title)
        assert.are.same({ "Author One", "Author Two" }, known.authors)
        assert.is_nil(title_only._stub_)
        assert.are.equal("Only A Title", title_only.title)
        assert.are.same({ "Unknown" }, title_only.authors)
        assert.is_true(unknown._stub_)
        assert.are.equal("unknown", unknown.title)
        assert.are.same({ "Unknown" }, unknown.authors)

        assert.are.same({ "Author A", "Author B", "Author C" }, findBook("ampersand.pdf").authors)

        -- authors are saved as a JSON array
        local f = assert(io.open(dir .. "/metadata.calibre", "rb"))
        local raw = f:read("*a")
        f:close()
        assert.is_truthy(raw:find('"authors"%s*:%s*%[%s*"Author One"%s*,%s*"Author Two"%s*%]'))
    end)

    it("a second init adds nothing and keeps the uuids", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub")
        touch(dir .. "/b.epub")
        CalibreMetadata:init(dir)
        local uuid_a, uuid_b = findBook("a.epub").uuid, findBook("b.epub").uuid

        CalibreMetadata:clean()
        CalibreMetadata:init(dir)
        assert.are.same({ "a.epub", "b.epub" }, lpaths())
        assert.are.equal(uuid_a, findBook("a.epub").uuid)
        assert.are.equal(uuid_b, findBook("b.epub").uuid)
    end)

    it("skips hidden, .sdr, unsupported and calibre files, and does not follow directory links", function()
        local dir = newLibrary()
        touch(dir .. "/ok.epub")
        touch(dir .. "/UP.EPUB")
        touch(dir .. "/sub/deep.pdf")
        touch(dir .. "/.hidden.epub")
        touch(dir .. "/.hid/in.epub")
        touch(dir .. "/Book.sdr/in.epub")
        touch(dir .. "/cover.jpg")
        touch(dir .. "/notes.json")
        touch(dir .. "/driveinfo.calibre", "{}")
        touch(dir .. "/.driveinfo.calibre", "{}")
        assert(lfs.link(dir, dir .. "/sub/loop", true)) -- would never end if followed
        assert(lfs.link(dir .. "/missing.epub", dir .. "/dangling.epub", true))
        CalibreMetadata:init(dir)
        -- the links would trip up the recursive cleanup of the temporary folder
        os.remove(dir .. "/sub/loop")
        os.remove(dir .. "/dangling.epub")

        assert.are.same({ "UP.EPUB", "ok.epub", "sub/deep.pdf" }, lpaths())
    end)

    it("a user extension list replaces the defaults and ignores case", function()
        local extensions = require("extensions")
        local original = extensions.user_overrides
        local dir = newLibrary()
        touch(dir .. "/a.xyz")
        touch(dir .. "/B.XyZ")
        touch(dir .. "/c.epub")
        extensions.user_overrides = { "XYZ" }
        local ok, err = pcall(CalibreMetadata.init, CalibreMetadata, dir)
        extensions.user_overrides = original
        assert.is_true(ok, err)
        assert.are.same({ "B.XyZ", "a.xyz" }, lpaths())
    end)

    it("skips the KOReader data folder inside the library", function()
        local DataStorage = require("datastorage")
        local original = DataStorage.getDataDir
        local dir = newLibrary()
        touch(dir .. "/keep.epub")
        touch(dir .. "/koreader/settings.epub")
        touch(dir .. "/koreader/sub/deep.epub")
        DataStorage.getDataDir = function() return dir .. "/koreader" end
        local ok, err = pcall(CalibreMetadata.init, CalibreMetadata, dir)
        DataStorage.getDataDir = original
        assert.is_true(ok, err)
        assert.are.same({ "keep.epub" }, lpaths())
    end)

    it("existing entries are never modified", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub", "aaaa")
        touch(dir .. "/b.azw", "bb")
        local entry = {
            uuid = "11111111-2222-3333-4444-555555555555",
            lpath = "a.epub",
            last_modified = "2000-01-01T00:00:00.000000+00:00",
            size = 999,
            title = "Calibre Title",
            authors = { "Some Author" },
            tags = { "t1" },
            series = rapidjson.null,
            series_index = rapidjson.null,
            author_sort = "Author, Some",
        }
        rapidjson.dump(rapidjson.array({ entry }), dir .. "/metadata.calibre")
        CalibreMetadata:init(dir)

        assert.are.same({ "a.epub", "b.azw" }, lpaths())
        local a = findBook("a.epub")
        assert.are.equal(entry.uuid, a.uuid)
        assert.are.equal(entry.last_modified, a.last_modified)
        assert.are.equal(999, a.size)
        assert.are.equal("Calibre Title", a.title)
        assert.are.same({ "Some Author" }, a.authors)
        assert.are.same({ "t1" }, a.tags)
    end)

    describe("scan scope", function()
        local dir
        local all = { "Books/a.epub", "Books/sub/c.epub", "other/b.epub" }
        local in_home = { "Books/a.epub", "Books/sub/c.epub" }

        before_each(function()
            dir = newLibrary()
            touch(dir .. "/Books/a.epub")
            touch(dir .. "/Books/sub/c.epub")
            touch(dir .. "/other/b.epub")
        end)

        local function scanWith(home_dir, home_only)
            G_reader_settings:saveSetting("home_dir", home_dir)
            if home_only ~= nil then
                G_reader_settings:saveSetting("calibre_wireless_scan_home_only", home_only)
            end
            CalibreMetadata:init(dir)
            return lpaths()
        end

        it("only home_dir is scanned by default and when set, lpath relative to the inbox", function()
            assert.are.same(in_home, scanWith(dir .. "/Books"))
            CalibreMetadata:clean()
            os.remove(dir .. "/metadata.calibre")
            assert.are.same(in_home, scanWith(dir .. "/Books", true))
        end)

        it("everything is scanned when the setting is false", function()
            assert.are.same(all, scanWith(dir .. "/Books", false))
        end)

        it("the whole inbox is scanned when home_dir is outside, missing or unset", function()
            local outside = newLibrary()
            assert.are.same(all, scanWith(outside))
            for _, home in ipairs({ dir .. "/nope", "" }) do
                CalibreMetadata:clean()
                os.remove(dir .. "/metadata.calibre")
                assert.are.same(all, scanWith(home))
            end
            CalibreMetadata:clean()
            os.remove(dir .. "/metadata.calibre")
            G_reader_settings:delSetting("home_dir")
            CalibreMetadata:init(dir)
            assert.are.same(all, lpaths())
        end)
    end)

    it("only calibre files, notes.json and a .sdr folder give 0 books", function()
        local dir = newLibrary()
        touch(dir .. "/metadata.calibre", "[]")
        touch(dir .. "/driveinfo.calibre", "{}")
        touch(dir .. "/notes.json", "{}")
        touch(dir .. "/Book.sdr/metadata.epub.lua", "return {}")
        CalibreMetadata:init(dir)
        assert.are.equal(0, #CalibreMetadata.books)
    end)
end)

-- Behavior that must not change: existing calibre files, entries and pruning are kept as they are,
-- and the search path (init with is_search) never writes anything.
describe("CalibreMetadata preservation (existing libraries and non-scan behavior)", function()
    local CalibreMetadata
    local lfs
    local util
    local rapidjson
    local original_package_path
    local original_loaded = {}
    local tmp_root
    local seed
    local counter = 0

    local supported = { "epub", "pdf", "azw", "mobi", "cbz", "txt", "EPUB", "Pdf" }
    local unsupported = { "jpg", "json", "lua", "bin", "xyz", "calibre", "sdr", "" }

    local function touch(path, content)
        util.makePath(path:match("^(.*)/[^/]*$"))
        local f = assert(io.open(path, "wb"))
        f:write(content or "x")
        f:close()
    end

    local function readAll(path)
        local f = io.open(path, "rb")
        if not f then return nil end
        local data = f:read("*a")
        f:close()
        return data
    end

    local function basename(path)
        return path and path:match("([^/]*)$")
    end

    local function newLibrary()
        counter = counter + 1
        local dir = tmp_root .. "/lib" .. counter
        util.makePath(dir)
        return dir
    end

    -- sorted names (not recursive) of the four calibre files that can exist in dir
    local calibre_names = {
        ["metadata.calibre"] = true, [".metadata.calibre"] = true,
        ["driveinfo.calibre"] = true, [".driveinfo.calibre"] = true,
    }
    local function calibreFiles(dir)
        local names = {}
        for name in lfs.dir(dir) do
            if calibre_names[name] then table.insert(names, name) end
        end
        table.sort(names)
        return names
    end

    local function makeEntry(lpath, n)
        return {
            uuid = string.format("00000000-0000-4000-8000-%012d", n),
            lpath = lpath,
            last_modified = "2001-02-03T04:05:06.000000+00:00",
            size = 12345 + n, -- deliberately different from the size on disk
            title = "Title " .. n,
            authors = { "Author " .. n },
            author_sort = "Author, " .. n,
            tags = { "tag" .. n },
            series = rapidjson.null,
            series_index = rapidjson.null,
        }
    end

    local function dumpEntries(path, entries)
        rapidjson.dump(rapidjson.array(entries), path, { pretty = true })
    end

    local function loadEntries(path)
        return assert(rapidjson.load_calibre(path))
    end

    -- compare the calibre fields of two entries
    local function sameEntry(a, b)
        for _, k in ipairs({ "uuid", "lpath", "last_modified", "size", "title" }) do
            assert.are.equal(a[k], b[k], "field " .. k .. " of " .. tostring(a.lpath))
        end
        assert.are.same(a.authors, b.authors)
        assert.are.same(a.tags, b.tags)
    end

    setup(function()
        require("commonrequire")
        lfs = require("libs/libkoreader-lfs")
        util = require("util")
        rapidjson = require("rapidjson")
        original_package_path = package.path
        for _, name in ipairs({ "extensions", "metadata" }) do
            original_loaded[name] = package.loaded[name]
            package.loaded[name] = nil
        end
        package.path = "plugins/calibre.koplugin/?.lua;" .. original_package_path
        CalibreMetadata = dofile("plugins/calibre.koplugin/metadata.lua")
        seed = os.time()
        math.randomseed(seed)
        tmp_root = os.tmpname()
        os.remove(tmp_root)
        util.makePath(tmp_root)
    end)

    teardown(function()
        package.path = original_package_path
        for name, mod in pairs(original_loaded) do
            package.loaded[name] = mod
        end
        if tmp_root then
            require("ffi/util").purgeDir(tmp_root)
        end
        G_reader_settings:delSetting("calibre_wireless_scan_home_only")
        G_reader_settings:delSetting("home_dir")
    end)

    before_each(function()
        CalibreMetadata:clean()
        G_reader_settings:delSetting("calibre_wireless_scan_home_only")
        G_reader_settings:delSetting("home_dir")
    end)

    after_each(function()
        G_reader_settings:delSetting("calibre_wireless_scan_home_only")
        G_reader_settings:delSetting("home_dir")
    end)

    it("existing hidden calibre files keep being used and no visible ones are created", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub", "aaaa")
        dumpEntries(dir .. "/.metadata.calibre", { makeEntry("a.epub", 1) })
        touch(dir .. "/.driveinfo.calibre", '{"device_name":"KOReader"}')
        CalibreMetadata:init(dir)

        assert.are.equal(".metadata.calibre", basename(CalibreMetadata.metadata))
        assert.are.equal(".driveinfo.calibre", basename(CalibreMetadata.driveinfo))
        assert.are.same({ ".driveinfo.calibre", ".metadata.calibre" }, calibreFiles(dir))
        assert.are.equal(1, #CalibreMetadata.books)
        sameEntry(makeEntry("a.epub", 1), loadEntries(dir .. "/.metadata.calibre")[1])
    end)

    it("hidden metadata without driveinfo still uses the hidden metadata and creates no visible file", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub")
        dumpEntries(dir .. "/.metadata.calibre", { makeEntry("a.epub", 1) })
        CalibreMetadata:init(dir)
        assert.are.equal(".metadata.calibre", basename(CalibreMetadata.metadata))
        assert.are.same({ ".metadata.calibre" }, calibreFiles(dir))
    end)

    it("existing visible calibre files are read and updated", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub")
        touch(dir .. "/b.pdf")
        -- c.epub is listed but gone, so init has to rewrite the file
        dumpEntries(dir .. "/metadata.calibre", {
            makeEntry("a.epub", 1), makeEntry("b.pdf", 2), makeEntry("c.epub", 3),
        })
        touch(dir .. "/driveinfo.calibre", '{"device_name":"KOReader"}')
        CalibreMetadata:init(dir)

        assert.are.equal("metadata.calibre", basename(CalibreMetadata.metadata))
        assert.are.equal("driveinfo.calibre", basename(CalibreMetadata.driveinfo))
        assert.are.same({ "driveinfo.calibre", "metadata.calibre" }, calibreFiles(dir))
        local saved = loadEntries(dir .. "/metadata.calibre")
        assert.are.equal(2, #saved)
        sameEntry(makeEntry("a.epub", 1), saved[1])
        sameEntry(makeEntry("b.pdf", 2), saved[2])
        -- the driveinfo file is read
        assert.are.equal("KOReader", CalibreMetadata.drive.device_name)
    end)

    it("an existing entry is unchanged after init, even if size and mtime differ on disk", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub", "0123456789")
        assert(lfs.touch(dir .. "/a.epub", 1000000000, 1000000000))
        dumpEntries(dir .. "/metadata.calibre", { makeEntry("a.epub", 7) })
        CalibreMetadata:init(dir)

        assert.are.equal(1, #CalibreMetadata.books)
        local expected = makeEntry("a.epub", 7)
        sameEntry(expected, CalibreMetadata.books[1])
        sameEntry(expected, loadEntries(dir .. "/metadata.calibre")[1])
        assert.are.equal(12352, CalibreMetadata.books[1].size)
        assert.are.equal("Title 7", CalibreMetadata.books[1].title)
        assert.are.same({ "Author 7" }, CalibreMetadata.books[1].authors)
    end)

    it("an entry whose file was deleted is pruned and the file is saved", function()
        local dir = newLibrary()
        touch(dir .. "/keep.epub")
        dumpEntries(dir .. "/metadata.calibre", { makeEntry("keep.epub", 1), makeEntry("gone.epub", 2) })
        CalibreMetadata:init(dir)

        assert.are.equal(1, #CalibreMetadata.books)
        assert.are.equal("keep.epub", CalibreMetadata.books[1].lpath)
        local saved = loadEntries(dir .. "/metadata.calibre")
        assert.are.equal(1, #saved)
        assert.are.equal("keep.epub", saved[1].lpath)
    end)

    it("pruning does not depend on the scan scope (entries outside home_dir)", function()
        local dir = newLibrary()
        util.makePath(dir .. "/Books")
        touch(dir .. "/Books/in.epub")
        touch(dir .. "/documents/out_kept.epub")
        dumpEntries(dir .. "/metadata.calibre", {
            makeEntry("Books/in.epub", 1),
            makeEntry("Books/in_gone.epub", 2),
            makeEntry("documents/out_kept.epub", 3),
            makeEntry("documents/out_gone.epub", 4),
        })
        for _, home_only in ipairs({ true, false }) do
            -- rewrite the same starting state on each pass
            dumpEntries(dir .. "/metadata.calibre", {
                makeEntry("Books/in.epub", 1),
                makeEntry("Books/in_gone.epub", 2),
                makeEntry("documents/out_kept.epub", 3),
                makeEntry("documents/out_gone.epub", 4),
            })
            CalibreMetadata:clean()
            G_reader_settings:saveSetting("home_dir", dir .. "/Books")
            G_reader_settings:saveSetting("calibre_wireless_scan_home_only", home_only)
            CalibreMetadata:init(dir)

            local lpaths = {}
            for _, book in ipairs(CalibreMetadata.books) do lpaths[book.lpath] = true end
            -- books outside home_dir are kept while their file exists, and pruned once it is gone
            assert.is_truthy(lpaths["documents/out_kept.epub"], "home_only=" .. tostring(home_only))
            assert.is_truthy(lpaths["Books/in.epub"], "home_only=" .. tostring(home_only))
            assert.is_falsy(lpaths["documents/out_gone.epub"], "home_only=" .. tostring(home_only))
            assert.is_falsy(lpaths["Books/in_gone.epub"], "home_only=" .. tostring(home_only))
            assert.are.equal(2, #loadEntries(dir .. "/metadata.calibre"))
        end
    end)

    it("init(dir, true) (search path) does not write files and does not create calibre files", function()
        local dir = newLibrary()
        touch(dir .. "/a.epub")
        touch(dir .. "/b.epub") -- unlisted on purpose
        dumpEntries(dir .. "/metadata.calibre", { makeEntry("a.epub", 1), makeEntry("gone.epub", 2) })
        local before = readAll(dir .. "/metadata.calibre")
        local attr_before = lfs.attributes(dir .. "/metadata.calibre")
        assert.is_true(CalibreMetadata:init(dir, true))

        assert.are.equal(before, readAll(dir .. "/metadata.calibre"))
        assert.are.equal(attr_before.modification, lfs.attributes(dir .. "/metadata.calibre", "modification"))
        assert.are.same({ "metadata.calibre" }, calibreFiles(dir))
        -- search keeps what is listed and does not scan the folder
        assert.is_truthy(#CalibreMetadata.books >= 2)
        for _, book in ipairs(CalibreMetadata.books) do
            assert.is_truthy(book.lpath == "a.epub" or book.lpath == "gone.epub")
        end

        -- without any metadata file there is nothing to search and nothing is created
        local empty = newLibrary()
        touch(empty .. "/a.epub")
        CalibreMetadata:clean()
        assert.is_false(CalibreMetadata:init(empty, true))
        assert.are.same({}, calibreFiles(empty))
    end)

    it("a folder with no ebooks reports 0 books and does not fail", function()
        local dir = newLibrary()
        touch(dir .. "/notes.json", "{}")
        touch(dir .. "/cover.jpg")
        touch(dir .. "/Book.sdr/metadata.epub.lua", "return {}")
        touch(dir .. "/metadata.calibre", "[]")
        local ok, res = pcall(CalibreMetadata.init, CalibreMetadata, dir)
        assert.is_true(ok)
        assert.is_true(res)
        assert.are.equal(0, #CalibreMetadata.books)
        assert.are.same({ "metadata.calibre" }, calibreFiles(dir))
        assert.are.equal(0, #loadEntries(dir .. "/metadata.calibre"))
    end)

    it("random trees where every supported ebook is listed keep books, names and content", function()
        local runs = 25
        for run = 1, runs do
            local info = string.format("seed=%d run=%d", seed, run)
            local dir = newLibrary()
            local listed = {}
            local present = {} -- lpath -> true, for files that really are in the tree
            local n = 0

            local function randomName()
                local base = "f" .. math.random(1, 1e6)
                if math.random(4) == 1 then base = "." .. base end
                return base
            end

            local nfiles = math.random(0, 25)
            for _ = 1, nfiles do
                local parts = {}
                for _ = 1, math.random(0, 2) do
                    local d = "d" .. math.random(1, 4)
                    if math.random(5) == 1 then d = d .. ".sdr" end
                    if math.random(8) == 1 then d = "." .. d end
                    table.insert(parts, d)
                end
                local is_ebook = math.random(2) == 1
                local ext = is_ebook and supported[math.random(#supported)]
                    or unsupported[math.random(#unsupported)]
                local name = randomName() .. (ext ~= "" and ("." .. ext) or "")
                table.insert(parts, name)
                local lpath = table.concat(parts, "/")
                if not present[lpath] then
                    touch(dir .. "/" .. lpath, string.rep("x", math.random(0, 50)))
                    present[lpath] = true
                    -- every supported, visible ebook outside .sdr and hidden folders is listed
                    local visible = not lpath:match("/%.") and not lpath:match("^%.") and not lpath:match("%.sdr/")
                    local ebook_ext = false
                    for _, e in ipairs(supported) do
                        if ext == e then ebook_ext = true end
                    end
                    if visible and ebook_ext then
                        n = n + 1
                        table.insert(listed, makeEntry(lpath, n))
                    end
                end
            end
            -- a few entries for files that are gone: they must be pruned
            local expected = {}
            for _, e in ipairs(listed) do table.insert(expected, e) end
            -- Ghost entries are never adjacent: prune() removes entries while iterating with
            -- ipairs, so two consecutive missing entries are not both removed. That is existing
            -- behavior that is not under test here, so the property does not rely on it.
            local all = {}
            local ghost_count = 0
            for _, e in ipairs(listed) do
                table.insert(all, e)
                if math.random(3) == 1 then
                    ghost_count = ghost_count + 1
                    table.insert(all, makeEntry("ghost/g" .. ghost_count .. ".epub", 1000 + ghost_count))
                end
            end
            if #listed == 0 and math.random(2) == 1 then
                table.insert(all, makeEntry("ghost/only.epub", 2000))
            end

            -- random combination of hidden/visible names, the metadata file always exists
            local hidden_meta = math.random(2) == 1
            local hidden_drive = math.random(2) == 1
            local with_drive = math.random(2) == 1
            local meta_name = (hidden_meta and "." or "") .. "metadata.calibre"
            local drive_name = (hidden_drive and "." or "") .. "driveinfo.calibre"
            dumpEntries(dir .. "/" .. meta_name, all)
            local files_before = { meta_name }
            if with_drive then
                touch(dir .. "/" .. drive_name, '{"device_name":"KOReader"}')
                table.insert(files_before, drive_name)
            end
            table.sort(files_before)

            CalibreMetadata:clean()
            CalibreMetadata:init(dir)

            assert.are.equal(meta_name, basename(CalibreMetadata.metadata), info)
            assert.are.same(files_before, calibreFiles(dir), info)
            assert.are.equal(#expected, #CalibreMetadata.books, info)
            local saved = loadEntries(dir .. "/" .. meta_name)
            assert.are.equal(#expected, #saved, info)
            for i, e in ipairs(expected) do
                sameEntry(e, CalibreMetadata.books[i])
                sameEntry(e, saved[i])
            end

            -- a second init gives the same result
            CalibreMetadata:clean()
            CalibreMetadata:init(dir)
            assert.are.equal(#expected, #CalibreMetadata.books, info)
            for i, e in ipairs(expected) do sameEntry(e, CalibreMetadata.books[i]) end
        end
    end)

    it("random trees list every supported visible file once and keep a pre-listed subset as it was", function()
        for run = 1, 25 do
            local info = string.format("seed=%d run=%d", seed, run)
            local dir = newLibrary()
            local expected, listed = {}, {}
            for i = 1, math.random(0, 30) do
                local parts, hidden = {}, false
                for _ = 1, math.random(0, 2) do
                    local d = "d" .. math.random(1, 3)
                    if math.random(6) == 1 then d = d .. ".sdr" end
                    if math.random(8) == 1 then d = "." .. d end
                    hidden = hidden or d:sub(1, 1) == "." or d:sub(-4) == ".sdr"
                    table.insert(parts, d)
                end
                local is_ebook = math.random(2) == 1
                local ext = is_ebook and supported[math.random(#supported)] or unsupported[math.random(#unsupported)]
                local name = (math.random(8) == 1 and ".f" or "f") .. i .. (ext ~= "" and "." .. ext or "")
                hidden = hidden or name:sub(1, 1) == "."
                table.insert(parts, name)
                local lpath = table.concat(parts, "/")
                touch(dir .. "/" .. lpath, string.rep("x", math.random(0, 20)))
                if is_ebook and not hidden then
                    table.insert(expected, lpath)
                    if math.random(2) == 1 then table.insert(listed, makeEntry(lpath, #expected)) end
                end
            end
            if #listed > 0 then dumpEntries(dir .. "/metadata.calibre", listed) end
            CalibreMetadata:clean()
            CalibreMetadata:init(dir)

            local got, by_lpath = {}, {}
            for _, book in ipairs(CalibreMetadata.books) do
                table.insert(got, book.lpath)
                by_lpath[book.lpath] = book
            end
            table.sort(got)
            table.sort(expected)
            assert.are.same(expected, got, info)
            for _, e in ipairs(listed) do sameEntry(e, by_lpath[e.lpath]) end
            assert.are.equal(#expected, #loadEntries(dir .. "/metadata.calibre"), info)
        end
    end)

    it("logs how long init takes on a few thousand files", function()
        local dir = newLibrary()
        local total = 3000
        for i = 1, total do
            touch(string.format("%s/d%d/f%d.%s", dir, i % 30, i, i % 5 == 0 and "jpg" or "epub"))
        end
        local start = os.clock()
        CalibreMetadata:init(dir)
        require("logger").warn(string.format("calibre init on %d files took %.0f ms", total, (os.clock() - start) * 1000))
        assert.are.equal(total - total / 5, #CalibreMetadata.books)
    end)
end)
describe("CalibreMetadata scan folder selection", function()
    local CalibreMetadata
    local lfs
    local util
    local original_package_path
    local original_loaded = {}
    local tmp_root
    local inbox, home, sibling, link

    setup(function()
        require("commonrequire")
        lfs = require("libs/libkoreader-lfs")
        util = require("util")
        original_package_path = package.path
        for _, name in ipairs({ "extensions", "metadata" }) do
            original_loaded[name] = package.loaded[name]
            package.loaded[name] = nil
        end
        package.path = "plugins/calibre.koplugin/?.lua;" .. original_package_path
        CalibreMetadata = dofile("plugins/calibre.koplugin/metadata.lua")
        tmp_root = os.tmpname()
        os.remove(tmp_root)
        inbox = tmp_root .. "/us"
        home = inbox .. "/Books"
        sibling = tmp_root .. "/us2"
        link = tmp_root .. "/link"
        util.makePath(home)
        util.makePath(sibling)
        assert(lfs.link(inbox, link, true))
    end)

    teardown(function()
        package.path = original_package_path
        for name, mod in pairs(original_loaded) do
            package.loaded[name] = mod
        end
        if tmp_root then
            require("ffi/util").purgeDir(tmp_root)
        end
    end)

    it("uses the inbox folder when the scan is not limited to home", function()
        assert.are.equal(inbox, CalibreMetadata.scanRoot(inbox, home, false))
    end)

    it("uses home when it is inside the inbox folder and the scan is limited to home", function()
        assert.are.equal(home, CalibreMetadata.scanRoot(inbox, home, true))
    end)

    it("uses the inbox folder when home is the inbox folder", function()
        assert.are.equal(inbox, CalibreMetadata.scanRoot(inbox, inbox, true))
    end)

    it("uses the inbox folder when home is unset, empty, missing or outside the inbox", function()
        assert.are.equal(inbox, CalibreMetadata.scanRoot(inbox, nil, true))
        assert.are.equal(inbox, CalibreMetadata.scanRoot(inbox, "", true))
        assert.are.equal(inbox, CalibreMetadata.scanRoot(inbox, inbox .. "/missing", true))
        assert.are.equal(inbox, CalibreMetadata.scanRoot(inbox, sibling, true))
    end)

    it("does not treat a sibling with a shared name prefix as inside", function()
        assert.is_false(CalibreMetadata.isInside(sibling, inbox))
        assert.is_true(CalibreMetadata.isInside(home, inbox))
    end)

    it("ignores trailing slashes", function()
        assert.is_true(CalibreMetadata.isInside(home .. "/", inbox .. "/"))
        assert.is_true(CalibreMetadata.isInside(inbox .. "/", inbox))
    end)

    it("does not let .. escape the inbox folder", function()
        local escape = home .. "/../../us2"
        assert.is_false(CalibreMetadata.isInside(escape, inbox))
        assert.are.equal(inbox, CalibreMetadata.scanRoot(inbox, escape, true))
    end)

    it("resolves symlinks on either side", function()
        assert.is_true(CalibreMetadata.isInside(link .. "/Books", inbox))
        assert.is_true(CalibreMetadata.isInside(home, link))
    end)
end)

describe("CalibreMetadata stubs with search and wireless", function()
    local CalibreMetadata
    local util
    local original_package_path
    local original_loaded = {}
    local modules = { "extensions", "metadata", "search", "wireless" }
    local tmp_root

    setup(function()
        require("commonrequire")
        util = require("util")
        original_package_path = package.path
        for _, name in ipairs(modules) do
            original_loaded[name] = package.loaded[name]
            package.loaded[name] = nil
        end
        package.path = "plugins/calibre.koplugin/?.lua;" .. original_package_path
        CalibreMetadata = require("metadata")
        tmp_root = os.tmpname()
        os.remove(tmp_root)
        util.makePath(tmp_root)
        for _, name in ipairs({ "a.epub", "sub/b.PDF", "c.jpg" }) do
            util.makePath((tmp_root .. "/" .. name):match("^(.*)/[^/]*$"))
            local f = assert(io.open(tmp_root .. "/" .. name, "wb"))
            f:write("x")
            f:close()
        end
    end)

    teardown(function()
        package.path = original_package_path
        for _, name in ipairs(modules) do
            package.loaded[name] = original_loaded[name]
        end
        if tmp_root then
            require("ffi/util").purgeDir(tmp_root)
        end
    end)

    before_each(function()
        CalibreMetadata:clean()
        G_reader_settings:delSetting("calibre_wireless_scan_home_only")
        G_reader_settings:delSetting("home_dir")
    end)

    it("search lists stub entries", function()
        CalibreMetadata:init(tmp_root)
        CalibreMetadata:clean()

        local CalibreSearch = require("search")
        local original = { CalibreSearch.libraries, CalibreSearch.cache_metadata, CalibreSearch.find_by_title }
        CalibreSearch.libraries = { [tmp_root] = true }
        CalibreSearch.cache_metadata = false
        CalibreSearch.find_by_title = true
        local ok, err = pcall(function()
            CalibreSearch.books = CalibreSearch:getMetadata()
            assert.are.equal(2, #CalibreSearch.books)
            local found = CalibreSearch:findBooks("b")
            assert.are.equal(1, #found)
            assert.are.equal("sub/b.PDF", found[1].lpath)
            local catalog = CalibreSearch:bookCatalog(CalibreSearch.books)
            assert.are.equal(2, #catalog)
            assert.is_truthy(catalog[1].info:find("Title: ", 1, true))
            -- a stub has no author: the placeholder shows, not "title - nil"
            for _, entry in ipairs(catalog) do
                assert.is_truthy(entry.text:find(" - Unknown", 1, true))
                assert.is_nil(entry.text:find("nil", 1, true))
            end
        end)
        CalibreSearch.libraries, CalibreSearch.cache_metadata, CalibreSearch.find_by_title = unpack(original)
        CalibreSearch.books = {}
        assert.is_true(ok, err)
    end)

    it("getBookCount reports the stub entries", function()
        CalibreMetadata:init(tmp_root)
        local CalibreWireless = require("wireless")
        local wireless = setmetatable({ responses = {} }, { __index = CalibreWireless })
        function wireless:sendJsonData(status, data)
            table.insert(self.responses, { status = status, data = data })
        end
        wireless:getBookCount({})

        assert.are.equal(3, #wireless.responses) -- the count, then one id per book
        assert.are.equal(2, wireless.responses[1].data.count)
        local lpaths = { wireless.responses[2].data.lpath, wireless.responses[3].data.lpath }
        table.sort(lpaths)
        assert.are.same({ "a.epub", "sub/b.PDF" }, lpaths)
    end)
end)
describe("CalibreMetadata prune", function()
    local CalibreMetadata
    local util
    local rapidjson
    local original_package_path
    local original_loaded = {}
    local tmp_root
    local counter = 0

    local function touch(path, content)
        util.makePath(path:match("^(.*)/[^/]*$"))
        local f = assert(io.open(path, "wb"))
        f:write(content or "x")
        f:close()
    end

    local function newLibrary()
        counter = counter + 1
        local dir = tmp_root .. "/lib" .. counter
        util.makePath(dir)
        return dir
    end

    local function makeEntry(lpath, n)
        return {
            uuid = string.format("00000000-0000-4000-8000-%012d", n),
            lpath = lpath,
            last_modified = "2001-02-03T04:05:06.000000+00:00",
            size = 12345 + n,
            title = "Title " .. n,
            authors = { "Author " .. n },
            author_sort = "Author, " .. n,
            tags = { "tag" .. n },
            series = rapidjson.null,
            series_index = rapidjson.null,
        }
    end

    -- Writes a metadata.calibre listing the given lpaths, in order, and creates
    -- the files of those that are not in missing (a set of lpaths).
    local function makeLibrary(lpaths, missing)
        local dir = newLibrary()
        local entries = {}
        for n, lpath in ipairs(lpaths) do
            entries[n] = makeEntry(lpath, n)
            if not missing[lpath] then
                touch(dir .. "/" .. lpath)
            end
        end
        rapidjson.dump(rapidjson.array(entries), dir .. "/metadata.calibre", { pretty = true })
        return dir
    end

    -- Runs init on dir, and checks that exactly the expected lpaths are left, in order,
    -- both in memory and in the saved file.
    local function checkInit(dir, expected)
        local pruned_before = CalibreMetadata.prune
        local pruned
        CalibreMetadata.prune = function(self)
            pruned = pruned_before(self)
            return pruned
        end
        local ok, err = pcall(CalibreMetadata.init, CalibreMetadata, dir)
        CalibreMetadata.prune = pruned_before
        assert(ok, err)
        local kept = {}
        for _, book in ipairs(CalibreMetadata.books) do
            table.insert(kept, book.lpath)
        end
        assert.are.same(expected, kept)
        local saved = {}
        for _, book in ipairs(assert(rapidjson.load_calibre(dir .. "/metadata.calibre"))) do
            table.insert(saved, book.lpath)
        end
        assert.are.same(expected, saved)
        return pruned
    end

    setup(function()
        require("commonrequire")
        util = require("util")
        rapidjson = require("rapidjson")
        original_package_path = package.path
        for _, name in ipairs({ "extensions", "metadata" }) do
            original_loaded[name] = package.loaded[name]
            package.loaded[name] = nil
        end
        package.path = "plugins/calibre.koplugin/?.lua;" .. original_package_path
        CalibreMetadata = dofile("plugins/calibre.koplugin/metadata.lua")
        tmp_root = os.tmpname()
        os.remove(tmp_root)
        util.makePath(tmp_root)
    end)

    teardown(function()
        package.path = original_package_path
        for name, mod in pairs(original_loaded) do
            package.loaded[name] = mod
        end
        if tmp_root then
            require("ffi/util").purgeDir(tmp_root)
        end
    end)

    before_each(function()
        CalibreMetadata:clean()
    end)

    it("prunes all consecutive missing books in a single init", function()
        local lpaths, missing, expected = { "keep1.epub" }, {}, { "keep1.epub" }
        for i = 1, 50 do
            local lpath = string.format("gone%02d.epub", i)
            table.insert(lpaths, lpath)
            missing[lpath] = true
        end
        for _, lpath in ipairs({ "keep2.epub", "keep3.epub" }) do
            table.insert(lpaths, lpath)
            table.insert(expected, lpath)
        end
        local dir = makeLibrary(lpaths, missing)
        assert.are.equal(50, checkInit(dir, expected))
    end)

    it("prunes isolated missing books and those at the start and the end", function()
        local lpaths = { "gone1.epub", "a.epub", "gone2.epub", "b.epub", "c.epub", "gone3.epub", "gone4.epub" }
        local missing = { ["gone1.epub"] = true, ["gone2.epub"] = true, ["gone3.epub"] = true, ["gone4.epub"] = true }
        local dir = makeLibrary(lpaths, missing)
        assert.are.equal(4, checkInit(dir, { "a.epub", "b.epub", "c.epub" }))
    end)
end)
