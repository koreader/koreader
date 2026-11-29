describe("khome library logic", function()
    local Kit, Books, lfs, tmp

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomeui.koplugin/?.lua;" .. package.path
        Kit = require("khomekit")
        Books = require("khomeui_books")
        lfs = require("libs/libkoreader-lfs")
    end)

    local function touch(path)
        local f = assert(io.open(path, "w"))
        f:write("x")
        f:close()
    end

    describe("turning lists into pages", function()
        it("fills each page and starts a new one when the next row doesn't fit", function()
            assert.are.same({ { 1, 3 }, { 4, 6 }, { 7, 7 } }, Kit.paginate({ 10, 10, 10, 10, 10, 10, 10 }, 30))
            assert.are.same({ { 1, 2 }, { 3, 3 } }, Kit.paginate({ 10, 20, 25 }, 30))
        end)

        it("always shows a row that is taller than the page, on a page of its own", function()
            assert.are.same({ { 1, 1 }, { 2, 2 }, { 3, 3 } }, Kit.paginate({ 10, 100, 10 }, 30))
        end)

        it("has one empty page for an empty list", function()
            assert.are.same({ { 1, 0 } }, Kit.paginate({}, 30))
        end)

        it("never leaves a heading alone at the bottom of a page", function()
            -- row 3 is a heading (kept with the row after it)
            local pages = Kit.paginate({ 10, 10, 10, 10 }, 30, { [3] = true })
            assert.are.same({ { 1, 2 }, { 3, 4 } }, pages)
        end)

        it("counts pages and clamps the page asked for", function()
            assert.are.equal(1, Kit.pageCount(0, 10))
            assert.are.equal(1, Kit.pageCount(10, 10))
            assert.are.equal(2, Kit.pageCount(11, 10))
            assert.are.same({ 11, 15, 2, 2 }, { Kit.pageRange(2, 10, 15) })
            assert.are.same({ 11, 15, 2, 2 }, { Kit.pageRange(99, 10, 15) })
            assert.are.same({ 1, 10, 1, 2 }, { Kit.pageRange(0, 10, 15) })
        end)
    end)

    describe("looking for books", function()
        setup(function()
            tmp = os.tmpname()
            os.remove(tmp)
            lfs.mkdir(tmp)
            for _, d in ipairs({ "/novels", "/novels/deep", "/.hidden", "/Book.sdr", "/koreader", "/system", "/novels/koreader" }) do
                lfs.mkdir(tmp .. d)
            end
            for _, f in ipairs({
                "/a.epub", "/notes.txt", "/.secret.epub", "/script.sh", "/Bought.azw3", "/Bought2.KFX",
                "/novels/b.epub", "/novels/deep/c.pdf", "/.hidden/d.epub", "/Book.sdr/metadata.epub.lua",
                "/koreader/help.epub", "/system/e.epub", "/novels/koreader/f.epub",
            }) do
                touch(tmp .. f)
            end
        end)

        teardown(function()
            os.execute("rm -rf '" .. tmp .. "'")
        end)

        local function scan(budget)
            local scanner = Books.newScanner{
                root = tmp .. "/",
                is_supported = function(path) return path:match("%.epub$") ~= nil or path:match("%.pdf$") ~= nil end,
            }
            local steps = 0
            while not scanner:step(budget) do
                steps = steps + 1
                assert.is_true(steps < 1000)
            end
            local names = {}
            for _, book in ipairs(scanner.books) do table.insert(names, (book.file:gsub("^" .. tmp:gsub("%p", "%%%0"), ""))) end
            table.sort(names)
            return names, scanner, steps
        end

        it("finds books in folders, and leaves out hidden, notes and system folders", function()
            local names = scan(200)
            assert.are.same({ "/a.epub", "/novels/b.epub", "/novels/deep/c.pdf", "/novels/koreader/f.epub" }, names)
        end)

        it("gives the same answer when the work is done a little at a time", function()
            local all = scan(200)
            local slow, _, steps = scan(1)
            assert.are.same(all, slow)
            assert.is_true(steps > 1)
        end)

        it("counts Kindle Store books it can't open, so their owner can be told", function()
            local _, scanner = scan(200)
            assert.are.equal(2, scanner.kindle_store)
            assert.is_true(Books.isKindleStoreFile("Novel.AZW3"))
            assert.is_true(Books.isKindleStoreFile("x.kfx"))
            assert.is_false(Books.isKindleStoreFile("x.epub"))
            assert.is_false(Books.isKindleStoreFile("azw3"))
        end)

        it("explains them in one sentence, with the right plural", function()
            assert.is_nil(Books.kindleStoreNote(0))
            assert.is_nil(Books.kindleStoreNote(nil))
            assert.truthy(Books.kindleStoreNote(1):find("1 book from the Kindle Store is", 1, true))
            assert.truthy(Books.kindleStoreNote(12):find("12 books from the Kindle Store are", 1, true))
        end)

        it("knows which folders to skip", function()
            assert.is_true(Books.skipFolder(".git", 3))
            assert.is_true(Books.skipFolder("My Book.sdr", 2))
            assert.is_true(Books.skipFolder("koreader", 1))
            assert.is_true(Books.skipFolder("KHome", 1))
            assert.is_false(Books.skipFolder("koreader", 2)) -- only at the top of the drive
            assert.is_false(Books.skipFolder("Novels", 1))
        end)
    end)

    describe("arranging books", function()
        local list
        before_each(function()
            list = {
                { file = "/1", name = "dune.epub", title = "Dune", authors = "Frank Herbert", series = "Dune", series_index = 1,
                  status = "reading", last_read = 300, added = 10 },
                { file = "/2", name = "emma.epub", title = "Emma", authors = "Jane Austen", status = "finished", last_read = 100, added = 30 },
                { file = "/3", name = "messiah.epub", title = "Dune Messiah", authors = "Frank Herbert", series = "Dune", series_index = 2,
                  status = "unread", added = 20 },
                { file = "/4", name = "anon.pdf", title = "anonymous notes", authors = "", status = "unread", added = 40 },
            }
        end)

        local function titles(books)
            local out = {}
            for _, book in ipairs(books) do table.insert(out, book.title) end
            return out
        end

        it("sorts by title without minding capitals, and leaves the original list alone", function()
            assert.are.same({ "anonymous notes", "Dune", "Dune Messiah", "Emma" }, titles(Books.sort(list, "title")))
            assert.are.equal("Dune", list[1].title)
        end)

        it("sorts by author, then by place in a series, with unknown authors last", function()
            assert.are.same({ "Dune", "Dune Messiah", "Emma", "anonymous notes" }, titles(Books.sort(list, "author")))
        end)

        it("sorts by last read, then by date added", function()
            assert.are.same({ "Dune", "Emma", "anonymous notes", "Dune Messiah" }, titles(Books.sort(list, "recent")))
            assert.are.same({ "anonymous notes", "Emma", "Dune Messiah", "Dune" }, titles(Books.sort(list, "added")))
            assert.are.same(titles(Books.sort(list, "recent")), titles(Books.sort(list, "no such order")))
        end)

        it("filters by reading state", function()
            assert.are.equal(4, #Books.filter(list, "all"))
            assert.are.same({ "Dune Messiah", "anonymous notes" }, titles(Books.filter(list, "unread")))
            assert.are.same({ "Dune" }, titles(Books.filter(list, "reading")))
            assert.are.same({ "Emma" }, titles(Books.filter(list, "finished")))
        end)

        it("searches titles, authors, series and file names, any case, every word", function()
            assert.are.same({ "Dune", "Dune Messiah" }, titles(Books.search(list, "DUNE")))
            assert.are.same({ "Dune Messiah" }, titles(Books.search(list, "herbert messiah")))
            assert.are.same({ "Emma" }, titles(Books.search(list, "austen")))
            assert.are.same({ "anonymous notes" }, titles(Books.search(list, ".pdf")))
            assert.are.same({}, titles(Books.search(list, "tolstoy")))
            assert.are.equal(4, #Books.search(list, "   "))
        end)

        it("groups by author with the unknown ones last", function()
            local groups = Books.group(list, "author")
            assert.are.equal("Frank Herbert", groups[1].title)
            assert.are.equal(2, #groups[1].books)
            assert.are.equal("Jane Austen", groups[2].title)
            assert.is_true(groups[#groups].other)
            assert.are.equal(1, #groups[#groups].books)
        end)

        it("groups by series", function()
            local groups = Books.group(list, "series")
            assert.are.equal("Dune", groups[1].title)
            assert.are.same({ "Dune", "Dune Messiah" }, titles(groups[1].books))
        end)
    end)

    describe("what Home shows", function()
        it("continues the newest unfinished book and lists the rest as recent", function()
            local history = {
                { file = "/done" }, { file = "/current" }, { file = "/gone", dim = true },
                { file = "/older" }, { file = "/current" }, { file = "/oldest" },
            }
            local status = { ["/done"] = "finished", ["/current"] = "reading", ["/older"] = "reading", ["/oldest"] = "finished" }
            local continue, recent = Books.pickFromHistory(history, function(f) return status[f] end, 2)
            assert.are.equal("/current", continue)
            assert.are.same({ "/done", "/older" }, recent)
        end)

        it("has nothing to continue when every book is finished, or there is no history", function()
            local continue, recent = Books.pickFromHistory({ { file = "/a" } }, function() return "finished" end)
            assert.is_nil(continue)
            assert.are.same({ "/a" }, recent)
            continue, recent = Books.pickFromHistory(nil, function() return "reading" end)
            assert.is_nil(continue)
            assert.are.same({}, recent)
        end)

        it("says how many books in plain words", function()
            assert.truthy(Books.countText(1):find("1 book", 1, true))
            assert.truthy(Books.countText(5):find("5 books", 1, true))
        end)
    end)
end)
