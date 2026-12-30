describe("Book status", function()
    local BookList, LuaSettings
    local file = "book-status-test.epub"

    setup(function()
        require("commonrequire")
        BookList = require("ui/widget/booklist")
        LuaSettings = require("luasettings")
    end)

    after_each(function()
        BookList.resetBookInfoCache(file)
    end)

    it("treats previously opened books without a summary or status as reading", function()
        BookList.setBookInfoCache(file, LuaSettings:wrap{})
        assert.are.equal("reading", BookList.getBookStatus(file))
        BookList.setBookInfoCache(file, LuaSettings:wrap{ summary = { rating = 4 } })
        assert.are.equal("reading", BookList.getBookStatus(file))
    end)

    it("marks an abandoned book as finished from the end-of-book popup", function()
        local ReaderStatus = require("apps/reader/modules/readerstatus")
        local settings = LuaSettings:wrap{ summary = { status = "dnf" } }
        ReaderStatus.markBook({ ui = { doc_settings = settings }, document = { file = file } })
        assert.are.equal("complete", settings:readSetting("summary").status)
        assert.are.equal("complete", BookList.getBookStatus(file))
    end)

    it("skips finished and abandoned books in both directions, but keeps on-hold books", function()
        local FileChooser = require("ui/widget/filechooser")
        local items = {}
        local chooser = { genItemTableFromPath = function() return items end }
        for i, status in ipairs({ "reading", "dnf", "complete", "abandoned" }) do
            local path = "/books/status-" .. i .. ".epub"
            items[i] = { path = path, is_file = true }
            BookList.setBookInfoCacheProperty(path, "status", status)
        end
        local next_file = FileChooser.getNextOrPreviousFileInFolder(chooser, items[1].path)
        local prev_file = FileChooser.getNextOrPreviousFileInFolder(chooser, items[4].path, true)
        for _, item in ipairs(items) do
            BookList.resetBookInfoCache(item.path)
        end
        assert.are.equal(items[4].path, next_file)
        assert.are.equal(items[1].path, prev_file)
    end)

    it("sorts abandoned books with finished books without changing progress", function()
        local function item(status)
            BookList.setBookInfoCache(file, LuaSettings:wrap{
                summary = { status = status },
                percent_finished = 0.42,
            })
            local book = { path = file, text = file }
            BookList.collates.percent_natural.item_func(book)
            return book
        end
        local dnf = item("dnf")
        assert.are.equal(item("complete").sort_percent, dnf.sort_percent)
        assert.are.equal(0.42, dnf.percent_finished)
    end)
end)
