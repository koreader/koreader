--[[
The Library tab: every book on the device.

Covers or a list; sorted, filtered, grouped and searched the way the reader chose
last time. Tap a book to open it, hold it for more (details, collections, mark as
finished, delete).

Other screens use:
    Library.openCollection(shell, name)   -- show one collection
    Library.bookSheet(shell, book)        -- the "hold a book" sheet
    Library.openBook(shell, book)
--]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local Kit = require("khomekit")
local Books = require("khomeui_books")
local Shell = require("khomeui_shell")

local Lib = Books.Library
local floor, max, min = math.floor, math.max, math.min

local Library = {
    page = 1,          -- page of the books grid
    group_page = 1,    -- page of the list of groups
    query = nil,       -- what is being searched for, if anything
}

-- ----------------------------------------------------------------------------
-- Choices that are remembered

local SORT_ITEMS = {
    { _("Recently read"), "recent" }, { _("Title"), "title" },
    { _("Author"), "author" }, { _("Date added"), "added" },
}
local FILTER_ITEMS = {
    { _("All books"), "all" }, { _("Unread"), "unread" },
    { _("Reading"), "reading" }, { _("Finished"), "finished" },
}
local GROUP_ITEMS = {
    { _("Nothing"), "none" }, { _("Author"), "author" },
    { _("Series"), "series" }, { _("Collection"), "collection" },
}
local VIEW_ITEMS = { { _("Covers"), "grid" }, { _("List"), "list" } }

local function known(items, value, default)
    for _i, item in ipairs(items) do
        if item[2] == value then return value end
    end
    return default
end

function Library.view() return known(VIEW_ITEMS, G_reader_settings:readSetting("khome_library_view"), "grid") end
function Library.sort() return known(SORT_ITEMS, G_reader_settings:readSetting("khome_library_sort"), "recent") end
function Library.filter() return known(FILTER_ITEMS, G_reader_settings:readSetting("khome_library_filter"), "all") end
function Library.group() return known(GROUP_ITEMS, G_reader_settings:readSetting("khome_library_group"), "none") end

local function choose(key, value)
    G_reader_settings:saveSetting(key, value)
    Library.page, Library.group_page = 1, 1
end

local function itemText(items, value)
    for _i, item in ipairs(items) do
        if item[2] == value then return item[1] end
    end
    return ""
end

-- ----------------------------------------------------------------------------
-- Which books, in which order

--- The books to show now: filtered, searched and sorted.
function Library.books(query)
    local list = Books.filter(Lib.books, Library.filter())
    if query and query ~= "" then list = Books.search(list, query) end
    return Books.sort(list, Library.sort())
end

function Library.groups(by)
    local groups = Books.group(Books.filter(Lib.books, Library.filter()), by, Lib:collections())
    if by ~= "series" then
        for _i, g in ipairs(groups) do g.books = Books.sort(g.books, Library.sort()) end
    end
    return groups
end

--[[--
How many covers fit: as many rows as keep covers at least `min_cover_w` wide.
Returns columns, rows, cover_w, cover_h for an area of width x height where each
cell also holds `text_h` of text and `gap` around the cover.
--]]
function Library.gridGeometry(width, height, text_h, min_cover_w, gap)
    for rows = 6, 1, -1 do
        local cover_h = floor(height / rows) - text_h - 2 * gap
        local cover_w = floor(cover_h / 1.5)
        if cover_w >= min_cover_w or rows == 1 then
            -- One row on a tall screen: don't let a single cover fill the screen.
            local max_w = floor(width / 2) - 2 * gap
            if cover_w > max_w then
                cover_w = max_w
                cover_h = floor(cover_w * 1.5)
            end
            cover_w = max(1, cover_w)
            cover_h = max(1, cover_h)
            local columns = max(1, min(8, floor(width / (cover_w + 2 * gap))))
            return columns, rows, cover_w, cover_h
        end
    end
end

-- ----------------------------------------------------------------------------
-- Doing things with a book

function Library.openBook(shell, book)
    if lfs.attributes(book.file, "mode") ~= "file" then
        Kit.error(_("This book is no longer on the device."), _("Send it again to read it."))
        Lib:markStale()
        Lib:ensure()
        return
    end
    shell:openBook(book.file)
end

local function refreshAfterChange(shell)
    Lib:refreshStates()
    shell:updateTop()
end

function Library.setFinished(book, finished)
    local DocSettings = require("docsettings")
    local BookList = require("ui/widget/booklist")
    local doc_settings = DocSettings:open(book.file)
    local summary = doc_settings:readSetting("summary") or {}
    if finished then
        summary.status = "complete"
    else
        -- Unread means starting again from the first page. Notes and highlights stay.
        summary.status = "reading"
        doc_settings:delSetting("percent_finished")
        doc_settings:delSetting("last_page")
        doc_settings:delSetting("last_xpointer")
    end
    summary.modified = os.date("%Y-%m-%d", os.time())
    doc_settings:saveSetting("summary", summary)
    doc_settings:flush()
    BookList.setBookInfoCache(book.file, doc_settings)
    local info = BookList.getBookInfo(book.file)
    book.status = Books.statusOf(info)
    book.percent = info.percent_finished
end

function Library.deleteBook(book)
    local ok = os.remove(book.file)
    if not ok then return false end
    local good, err = pcall(function()
        require("ui/widget/booklist").resetBookInfoCache(book.file)
        require("docsettings").updateLocation(book.file) -- removes the book's notes folder
        require("readhistory"):fileDeleted(book.file)
        require("readcollection"):removeItem(book.file)
        local manager = Kit.Covers.manager()
        if manager then manager:deleteBookInfo(book.file) end
    end)
    if not good then logger.warn("khomeui: tidying up after a deleted book failed:", err) end
    Lib:remove(book.file)
    return true
end

local function collectionsPanel(shell, book)
    local ReadCollection = require("readcollection")
    local changed = false
    local panel
    panel = Kit.Panel:new{
        title = _("Collections"),
        position = "center",
        close_text = _("Done"),
        on_close = function()
            if changed then shell:updateTop() end
        end,
        build = function(p, width, max_h)
            local rows = {}
            for _i, coll in ipairs(Lib:collections()) do
                table.insert(rows, Kit.toggleRow{
                    title = coll.title,
                    checked_func = function() return ReadCollection:isFileInCollection(book.file, coll.name) end,
                    on_change = function(on)
                        if on then
                            ReadCollection:addItem(book.file, coll.name)
                            ReadCollection:write({ [coll.name] = true })
                        else
                            ReadCollection:removeItem(book.file, coll.name)
                        end
                        changed = true
                    end,
                })
            end
            table.insert(rows, Kit.row{
                title = _("New collection"), icon = "plus", chevron = true,
                on_tap = function()
                    Kit.input{
                        title = _("New collection"), hint = _("Name"),
                        on_done = function(name)
                            name = util.trim(name or "")
                            if name == "" then return end
                            if not ReadCollection.coll[name] then
                                ReadCollection:addCollection(name)
                            end
                            ReadCollection:addItem(book.file, name)
                            ReadCollection:write({ [name] = true })
                            changed = true
                            p:update()
                        end,
                    }
                end,
            })
            local total = 0
            for _i, row in ipairs(rows) do
                row:layout(width)
                total = total + row:getSize().h
            end
            return Kit.List:new{ width = width, height = min(total, max_h), rows = rows }
        end,
    }
    return panel:show()
end

--- Title, author, series, description, format and size. No file paths.
function Library.detailsPage(shell, book)
    return Kit.Page:new{
        title = _("Book details"),
        khome_library = true,
        rows = function(page)
            local pad = Kit.pad()
            local width = page.width
            local cover_w = floor(min(width * 0.3, Kit.mm(32)))
            local text_w = width - cover_w - 3 * pad
            local head = HorizontalGroup:new{
                align = "center",
                HorizontalSpan:new{ width = pad },
                Kit.cover{ book = book, width = cover_w, height = floor(cover_w * 1.5) },
                HorizontalSpan:new{ width = pad },
                VerticalGroup:new{
                    align = "left",
                    Kit.text(book.title, "title", { wrap = true, max_lines = 4, width = text_w }),
                    VerticalSpan:new{ width = floor(pad / 2) },
                    Kit.text(Books.authorsLine(book) or _("Unknown author"), "body",
                        { wrap = true, max_lines = 2, width = text_w }),
                    VerticalSpan:new{ width = pad },
                    Kit.text(Books.progressText(book), "small", { width = text_w }),
                },
            }
            local rows = {
                VerticalGroup:new{ VerticalSpan:new{ width = pad }, head, VerticalSpan:new{ width = pad },
                    Kit.line(width, Size.line.medium, Blitbuffer.COLOR_GRAY) },
            }
            if book.series then
                local series = book.series
                if book.series_index then
                    series = T(_("%1, book %2"), series, string.format("%g", book.series_index))
                end
                table.insert(rows, Kit.row{ title = _("Series"), value = series })
            end
            table.insert(rows, Kit.row{ title = _("Format"), value = book.format })
            table.insert(rows, Kit.row{ title = _("Size"), value = Books.sizeText(book.size) })
            local description = book.description
            if description and description ~= "" then
                description = util.htmlToPlainTextIfHtml(description)
                table.insert(rows, Kit.sectionHeader(_("About this book")))
                -- One paragraph per row, so a long description flows over pages.
                for paragraph in description:gmatch("[^\n]+") do
                    paragraph = util.trim(paragraph)
                    if paragraph ~= "" then table.insert(rows, Kit.textRow(paragraph, { role = "small" })) end
                end
            end
            return rows
        end,
        footer = function(page, width)
            local pad = Kit.pad()
            return VerticalGroup:new{
                align = "center",
                CenterContainer:new{
                    dimen = Geom:new{ w = width, h = Kit.touch_size() + 2 * pad },
                    Kit.button{
                        text = _("Open"), primary = true, width = width - 2 * pad,
                        on_tap = function() Library.openBook(shell, book) end,
                    },
                },
            }
        end,
    }
end

--- The sheet for a long press on a book.
function Library.bookSheet(shell, book)
    local items = {
        { text = _("Open"), primary = true, on_tap = function() Library.openBook(shell, book) end },
        { text = _("Book details"), on_tap = function() Kit.push(Library.detailsPage(shell, book)) end },
        { text = _("Add to or remove from collections"), on_tap = function() collectionsPanel(shell, book) end },
    }
    if book.status ~= "finished" then
        table.insert(items, { text = _("Mark as finished"), on_tap = function()
            Library.setFinished(book, true)
            refreshAfterChange(shell)
        end })
    end
    if book.status ~= "unread" then
        table.insert(items, { text = _("Mark as unread"), on_tap = function()
            Library.setFinished(book, false)
            refreshAfterChange(shell)
        end })
    end
    table.insert(items, { text = _("Delete"), on_tap = function()
        Kit.confirm{
            text = T(_("Delete “%1” from this device? This can't be undone."), book.title),
            ok_text = _("Delete"),
            on_ok = function()
                if Library.deleteBook(book) then
                    refreshAfterChange(shell)
                else
                    Kit.error(_("The book couldn't be deleted."), _("Restart the device and try again."))
                end
            end,
        }
    end })
    return Kit.sheet{ title = book.title, items = items }
end

-- ----------------------------------------------------------------------------
-- Drawing books

local function bookTile(shell, book, cell_w, geometry)
    local gap = geometry.gap
    return Kit.tappable{
        VerticalGroup:new{
            align = "center",
            Kit.cover{ book = book, width = geometry.cover_w, height = geometry.cover_h },
            VerticalSpan:new{ width = floor(gap / 2) },
            CenterContainer:new{
                dimen = Geom:new{ w = cell_w - gap, h = geometry.text_h - floor(gap / 2) },
                Kit.text(book.title, "small", { width = cell_w - gap }),
            },
        },
        on_tap = function() Library.openBook(shell, book) end,
        on_hold = function() Library.bookSheet(shell, book) end,
    }
end

local function bookRow(shell, book, width, height)
    local pad = Kit.pad()
    local line_h = Size.line.medium
    local inner_h = height - line_h
    local cover_h = inner_h - pad
    local cover_w = floor(cover_h / 1.5)
    local progress = Kit.text(Books.progressText(book), "small")
    local text_w = max(1, width - cover_w - progress:getSize().w - 5 * pad)
    local dimen = Geom:new{ w = width, h = inner_h }
    local text = VerticalGroup:new{
        align = "left",
        Kit.text(book.title, "body", { width = text_w, bold = true }),
    }
    local authors = Books.authorsLine(book)
    if authors then table.insert(text, Kit.text(authors, "small", { width = text_w })) end
    return Kit.tappable{
        VerticalGroup:new{
            align = "left",
            OverlapGroup:new{
                dimen = dimen:copy(),
                allow_mirroring = false,
                LeftContainer:new{ dimen = dimen:copy(), HorizontalGroup:new{
                    align = "center",
                    HorizontalSpan:new{ width = pad },
                    Kit.cover{ book = book, width = cover_w, height = cover_h },
                    HorizontalSpan:new{ width = pad },
                    text,
                } },
                RightContainer:new{ dimen = dimen:copy(), HorizontalGroup:new{
                    progress, HorizontalSpan:new{ width = pad },
                } },
            },
            Kit.line(width, line_h, Blitbuffer.COLOR_GRAY),
        },
        on_tap = function() Library.openBook(shell, book) end,
        on_hold = function() Library.bookSheet(shell, book) end,
    }
end

--- A paged view of `books` as covers or as a list. `memory` keeps the page number.
function Library.booksView(shell, books, width, height, memory, empty_text)
    memory = memory or {}
    local pad = Kit.pad()
    local common = {
        width = width, height = height, items = books, page = memory.page or 1,
        empty_text = empty_text or _("No books here."),
        on_page_change = function(n) memory.page = n end,
    }
    if Library.view() == "list" then
        local row_h = floor(Kit.touch_size() * 1.5)
        local fits = max(1, floor(height / row_h))
        if #books > fits then fits = max(1, floor((height - Kit.pagerHeight()) / row_h)) end
        common.columns, common.rows = 1, fits
        common.cell = function(book, w, h) return bookRow(shell, book, w, min(h, floor(row_h * 1.15))) end
        return Kit.Grid:new(common)
    end
    local gap = floor(pad / 2)
    local text_h = Kit.text("Ag", "small"):getSize().h + gap
    local min_cover_w = Kit.mm(17)
    local columns, rows, cover_w, cover_h = Library.gridGeometry(width, height, text_h, min_cover_w, gap)
    if #books > columns * rows then
        columns, rows, cover_w, cover_h =
            Library.gridGeometry(width, height - Kit.pagerHeight(), text_h, min_cover_w, gap)
    end
    local geometry = { cover_w = cover_w, cover_h = cover_h, text_h = text_h, gap = gap }
    common.columns, common.rows = columns, rows
    common.cell = function(book, w) return bookTile(shell, book, w, geometry) end
    return Kit.Grid:new(common)
end

-- A page showing one group (an author, a series, a collection).
local function groupPage(shell, by, key, title)
    local memory = {}
    return Kit.Page:new{
        title = title,
        khome_library = true,
        build = function(page, width, height)
            local books = {}
            for _i, g in ipairs(Library.groups(by)) do
                if g.key == key then
                    books = g.books
                    break
                end
            end
            local pad = Kit.pad()
            local summary = Kit.text(Books.countText(#books), "small", { width = width - 2 * pad })
            local summary_h = summary:getSize().h + pad
            return VerticalGroup:new{
                align = "left",
                CenterContainer:new{ dimen = Geom:new{ w = width, h = summary_h }, summary },
                Library.booksView(shell, books, width, height - summary_h, memory),
            }
        end,
    }
end

--- Show one collection (Home's collection buttons).
function Library.openCollection(shell, name)
    shell:showTab("library")
    local title = name
    for _i, coll in ipairs(Lib:collections()) do
        if coll.name == name then title = coll.title end
    end
    Kit.push(groupPage(shell, "collection", name, title))
end

local function optionsPage()
    return Kit.Page:new{
        title = _("Sort and filter"),
        khome_library = true,
        rows = function()
            return {
                Kit.choiceRow{
                    title = _("Sort by"), subtitle = _("The order books are shown in."),
                    items = SORT_ITEMS, value_func = Library.sort,
                    on_choose = function(v) choose("khome_library_sort", v) end,
                },
                Kit.choiceRow{
                    title = _("Show"), subtitle = _("Which books are shown."),
                    items = FILTER_ITEMS, value_func = Library.filter,
                    on_choose = function(v) choose("khome_library_filter", v) end,
                },
                Kit.choiceRow{
                    title = _("Group by"), subtitle = _("Put books by the same author, series or collection together."),
                    items = GROUP_ITEMS, value_func = Library.group,
                    on_choose = function(v) choose("khome_library_group", v) end,
                },
                Kit.choiceRow{
                    title = _("View"), subtitle = _("Show book covers or a list of titles."),
                    items = VIEW_ITEMS, value_func = Library.view,
                    on_choose = function(v) choose("khome_library_view", v) end,
                },
            }
        end,
    }
end

local function message(width, height, text, buttons)
    local pad = Kit.pad()
    local group = VerticalGroup:new{
        align = "center",
        Kit.text(text, "body", { wrap = true, align = "center", width = width - 6 * pad }),
    }
    for _i, button in ipairs(buttons or {}) do
        table.insert(group, VerticalSpan:new{ width = pad })
        button.width = min(width - 6 * pad, Kit.mm(80))
        table.insert(group, Kit.button(button))
    end
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = height }, group }
end

--- "Send books over Wi-Fi" for empty screens: the khome system plugin answers the event.
function Library.sendOverWifi()
    local handled = UIManager:broadcastEvent(Event:new("khomeWifiTransfer"))
    if not handled then
        Kit.error(_("Sending books over Wi-Fi isn't available on this device."),
            _("Connect it to a computer with a USB cable to copy books."))
    end
end

function Library.build(shell, width, height)
    local pad = Kit.pad()
    local ts = Kit.touch_size()
    if Lib.state ~= "ready" then
        local text = _("Looking for books…")
        if Lib.found > 0 then text = text .. "\n" .. Books.countText(Lib.found) end
        return message(width, height, text)
    end
    if not Lib.root then
        return message(width, height, _("No books folder was found. Choose a home folder in KOReader's file browser."))
    end
    if #Lib.books == 0 then
        return message(width, height, _("There are no books yet."), {
            { text = _("Send books over Wi-Fi"), primary = true, on_tap = Library.sendOverWifi },
            { text = _("Visit the store"), on_tap = function() shell:showTab("store") end },
        })
    end

    local view, group = Library.view(), Library.group()
    local query = Library.query
    local toolbar = Kit.buttonRow{
        width = width - 2 * pad,
        {
            text = query and _("Clear search") or _("Search"), icon = not query and "appbar.search" or nil,
            role = "small",
            on_tap = function()
                if Library.query then
                    Library.query = nil
                    Library.page = 1
                    shell:updateTab("library")
                    return
                end
                Kit.input{
                    title = _("Search your library"), hint = _("Title or author"),
                    on_done = function(text)
                        text = util.trim(text or "")
                        Library.query = text ~= "" and text or nil
                        Library.page = 1
                        shell:updateTab("library")
                    end,
                }
            end,
        },
        {
            text = view == "grid" and _("Show as list") or _("Show covers"), role = "small",
            on_tap = function()
                choose("khome_library_view", view == "grid" and "list" or "grid")
                shell:updateTab("library")
            end,
        },
        {
            text = _("Sort and filter"), role = "small",
            on_tap = function() Kit.push(optionsPage()) end,
        },
    }
    local head = VerticalGroup:new{
        align = "center",
        VerticalSpan:new{ width = floor(pad / 2) },
        CenterContainer:new{ dimen = Geom:new{ w = width, h = ts }, toolbar },
    }

    local body_text, body
    if group ~= "none" and not query then
        local groups = Library.groups(group)
        body_text = T(_("%1 · Grouped by %2"), Books.countText(#Books.filter(Lib.books, Library.filter())),
            itemText(GROUP_ITEMS, group):lower())
        local rows = {}
        for _i, g in ipairs(groups) do
            table.insert(rows, Kit.row{
                title = g.title, value = Books.countText(#g.books), chevron = true,
                on_tap = function() Kit.push(groupPage(shell, group, g.key, g.title)) end,
            })
        end
        body = function(w, h)
            if #rows == 0 then return message(w, h, _("No books match.")) end
            return Kit.List:new{
                width = w, height = h, rows = rows, page = Library.group_page,
                on_page_change = function(n) Library.group_page = n end,
            }
        end
    else
        local books = Library.books(query)
        if query then
            body_text = T(_("%1 for “%2”"), Books.countText(#books), query)
        else
            body_text = T("%1 · %2", Books.countText(#books), itemText(SORT_ITEMS, Library.sort()))
            if Library.filter() ~= "all" then
                body_text = body_text .. " · " .. itemText(FILTER_ITEMS, Library.filter())
            end
            if (Lib.kindle_store or 0) > 0 then
                body_text = body_text .. " · " .. T(N_("%1 Kindle Store book not shown", "%1 Kindle Store books not shown", Lib.kindle_store), Lib.kindle_store)
            end
        end
        body = function(w, h)
            return Library.booksView(shell, books, w, h, Library, _("No books match."))
        end
    end
    local summary = Kit.text(body_text, "small", { width = width - 2 * pad })
    table.insert(head, CenterContainer:new{
        dimen = Geom:new{ w = width, h = summary:getSize().h + floor(pad / 2) }, summary,
    })
    table.insert(head, Kit.line(width, Size.line.medium, Blitbuffer.COLOR_GRAY))
    local head_h = head:getSize().h
    return VerticalGroup:new{ align = "left", head, body(width, height - head_h) }
end

-- The list of books changed: show it, if a library screen is what is on screen.
Lib:subscribe(function(what)
    if not Shell.shown then return end
    local page = Shell:topPage()
    if page then
        if page.khome_library and what ~= "progress" then page:update() end
    elseif Shell.current == "library" then
        Shell:updateTab("library")
    end
end)

Shell:registerTab{
    id = "library",
    title = _("Library"),
    icon = "library",
    order = 20,
    build = Library.build,
    on_show = function() Lib:ensure() end,
}

return Library
