describe("Book status", function()
    local BookList, LuaSettings, filemanagerutil
    local file = "book-status-test.epub"

    setup(function()
        require("commonrequire")
        BookList = require("ui/widget/booklist")
        LuaSettings = require("luasettings")
        filemanagerutil = require("apps/filemanager/filemanagerutil")
    end)

    after_each(function()
        BookList.resetBookInfoCache(file)
    end)

    local function openSelector(settings, callback)
        local caller = {}
        local button = filemanagerutil.genStatusButton(settings, caller, callback)
        caller.file_dialog = require("ui/widget/buttondialog"):new{ buttons = { { button } } }
        button.callback()
        return button, require("ui/uimanager"):getTopmostVisibleWidget()
    end

    it("shows New for unopened books and defaults opened books to Reading", function()
        BookList.setBookInfoCacheProperty(file, "been_opened", false)
        local button, picker = openSelector(file, function() error("Unexpected status change") end)
        assert.are.equal("New ▾", button.text)
        for _, row in ipairs(picker.buttons) do
            assert.is_false(row[1].checked_func())
        end
        picker:onClose()
        assert.are.equal("new", BookList.getBookStatus(file))

        local settings = LuaSettings:wrap{ doc_path = file }
        button, picker = openSelector(settings, function() error("Unexpected status change") end)
        assert.are.equal("Reading ▾", button.text)
        assert.is_true(picker.buttons[1][1].checked_func())
        picker.buttons[1][1].callback()
        assert.is_nil(settings:readSetting("summary"))
    end)

    it("includes New only in filters and keeps the same status order", function()
        local choices = BookList.getStatusSelectorValues()
        local filters = BookList.getStatusSelectorValues(true)
        assert.are.equal("new", filters[1][2])
        assert.are.equal(#BookList.reading_statuses, #choices)
        assert.are.equal(#choices + 1, #filters)
        for i, status in ipairs(BookList.reading_statuses) do
            assert.are.equal(status, choices[i][2])
            assert.are.equal(status, filters[i+1][2])
        end
    end)

    it("keeps the legacy on-hold status separate from abandoned", function()
        local settings = LuaSettings:wrap{
            doc_path = file,
            summary = { status = "abandoned", rating = 4, note = "Review" },
            percent_finished = 0.42,
        }
        local refreshed = false
        local function refresh() refreshed = true end
        local button, picker = openSelector(settings, refresh)
        assert.are.equal("On hold ▾", button.text)
        local rows = picker.buttons
        assert.are.equal(4, #rows)
        assert.are.equal("Reading", rows[1][1].text)
        assert.are.equal("On hold", rows[2][1].text)
        assert.is_true(rows[2][1].checked_func())
        assert.are.equal("Finished", rows[3][1].text)
        assert.are.equal("Abandoned", rows[4][1].text)
        assert.is_false(rows[4][1].checked_func())
        rows[4][1].callback()
        assert.is_true(refreshed)
        assert.are.equal("dnf", BookList.getBookStatus(file))
        local summary = settings:readSetting("summary")
        assert.are.equal("dnf", summary.status)
        assert.are.equal("Review", summary.note)
        assert.are.equal(4, summary.rating)
        assert.are.equal(0.42, settings:readSetting("percent_finished"))

        BookList.setBookInfoCache(file, settings)
        assert.are.equal("dnf", BookList.getBookStatus(file))
        assert.are.equal("Abandoned", BookList.getBookStatusString("dnf"))
        button, picker = openSelector(settings, refresh)
        assert.are.equal("Abandoned ▾", button.text)
        assert.is_true(picker.buttons[4][1].checked_func())
        picker.buttons[1][1].callback()
        assert.are.equal("reading", BookList.getBookStatus(file))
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

    it("selects Abandoned in the reader for a dnf book", function()
        local BookStatusWidget = require("ui/widget/bookstatuswidget")
        local switch
        local group = BookStatusWidget.generateSwitchGroup({
            summary = { status = "dnf" },
            mergeLayoutInVertical = function(_, widget) switch = widget end,
        }, require("device").screen:getWidth())
        assert.are.equal("Abandoned", switch.toggle[switch.position])
        assert.are.equal("dnf", switch.args[switch.position])
        group:free()
    end)

    it("offers the same choices for multiple books even when disabled", function()
        local rows = filemanagerutil.genMultipleStatusButtonRows({}, function() end, true)
        assert.are.equal("On hold", rows[1][2].text)
        assert.are.equal("Abandoned", rows[2][2].text)
        for _, row in ipairs(rows) do
            for _, button in ipairs(row) do
                assert.is_false(button.enabled)
            end
        end
    end)
end)
