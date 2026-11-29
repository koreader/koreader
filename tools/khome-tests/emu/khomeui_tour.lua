--[[
A tour of khome's interface with a few books: every screen gets a screenshot.

    mkdir -p /tmp/khomeui-lib && cp spec/unit/data/{juliet,leaves}.epub spec/unit/data/{sample,2col,paper}.pdf /tmp/khomeui-lib/
    tools/khome-tests/emu.sh -o /tmp/khomeui-shots -e KHOME_LIBRARY_DIR=/tmp/khomeui-lib \
        tools/khome-tests/emu/khomeui_tour.lua /tmp/khomeui-lib
    (add -W 600 -H 800 -D 167 for an old 6" Kindle)

It opens a book and turns a few pages so there is reading history, makes a
collection, marks a book as finished and adds a little reading time, then visits
Home, Library (covers, list, groups, search), the book sheet and details, Quick
settings and the three placeholder tabs. Taps go through the real touch handling.
--]]
local function load_helpers()
    local dir = os.getenv("KHOME_EMU_SCRIPT"):match("(.*)/")
    local chunk = assert(loadfile(dir .. "/khomeui_common.lua"))
    setfenv(chunk, getfenv(2))
    return chunk()
end
local H = load_helpers().start()
local shell, Books = H.shell, H.Books
local Lib = Books.Library
local dir = assert(os.getenv("KHOME_LIBRARY_DIR"), "set KHOME_LIBRARY_DIR")

H.waitForLibrary()
assert(#Lib.books >= 4, "expected a few books in " .. dir)
wait(6) -- covers are fetched in the background
shot("home_first_run")

-- Read a little of one book, so there is something to continue.
shell:openBook(dir .. "/juliet.epub")
wait(4)
assert(not shell.shown, "the shell should be gone while a book is open")
for _ = 1, 12 do event("GotoViewRel", 1) end
wait(1)
shot("reader")
event("KhomeHome")
wait(3)
shell = ui().khomeui.shell
assert(shell.shown and shell.current == "home", "Home should be back after the book")

-- And a second one, so "Recent" has something too.
shell:openBook(dir .. "/leaves.epub")
wait(4)
for _ = 1, 3 do event("GotoViewRel", 1) end
wait(1)
event("KhomeHome")
wait(3)
shell:openBook(dir .. "/juliet.epub")
wait(4)
event("GotoViewRel", 1)
event("KhomeHome")
wait(3)
H.shell = ui().khomeui.shell
shell = H.shell

-- A collection, a finished book and some reading time.
local ReadCollection = require("readcollection")
ReadCollection:addItem(dir .. "/juliet.epub", "favorites")
ReadCollection:addCollection("Poetry")
ReadCollection:addItem(dir .. "/leaves.epub", "Poetry")
ReadCollection:addCollection("For work")
ReadCollection:addItem(dir .. "/sample.pdf", "For work")
ReadCollection:addItem(dir .. "/2col.pdf", "For work")
ReadCollection:write()
require("khomeui_library").setFinished(Lib.by_file[dir .. "/sample.pdf"], true)
local ok, err = pcall(function()
    local SQ3 = require("lua-ljsqlite3/init")
    local conn = SQ3.open(require("datastorage"):getSettingsDir() .. "/statistics.sqlite3")
    local now = os.time()
    conn:exec(string.format("INSERT OR REPLACE INTO page_stat_data VALUES (1, 1, %d, 1500, 100);", now - 60))
    conn:exec(string.format("INSERT OR REPLACE INTO page_stat_data VALUES (1, 2, %d, 9900, 100);", now - 26 * 3600))
    conn:close()
end)
if not ok then print("khome-emu: no reading statistics for the screenshot:", err) end
require("khomeui_home")._stats_at = nil
Lib:refreshStates()
shell:updateTab("home")
wait(5)
shot("home")
assert(#H.bookWidgets() >= 2, "Home should show the card and some covers")

-- Library: covers
H.tapTab(2)
assert(shell.current == "library", "the Library tab did not open")
wait(5)
shot("library_grid")
local tiles = H.bookWidgets()
assert(#tiles == #Lib.books, "every book should have a tile, got " .. #tiles)

-- Hold a book: the sheet
hold(H.centre(tiles[1]))
wait(0.5)
shot("book_sheet")
assert(#H.Kit._panels == 1, "holding a book should open the sheet")
H.closePanels()

-- Book details
local Library = require("khomeui_library")
H.Kit.push(Library.detailsPage(shell, Lib.by_file[dir .. "/juliet.epub"]))
wait(1.5)
shot("book_details")
H.tapBack()
assert(#shell.pages == 0, "Back should close the details page")

-- Library: list
H.tapToolbar(2)
assert(Library.view() == "list", "the view button should switch to the list")
wait(1.5)
shot("library_list")

-- Sort and filter
H.tapToolbar(3)
assert(#shell.pages == 1, "Sort and filter should open a page")
wait(0.5)
shot("library_options")
-- the third row is "Group by": pick Author through the real dialog
local rows = shell:topPage().list.rows
tap(H.centre(rows[3]))
wait(0.5)
shot("choice_dialog")
assert(#H.Kit._panels == 1, "a choice dialog should be open")
local radio_rows = H.find(H.Kit._panels[1], function(w) return rawget(w, "kind") == nil and w.spec and w.spec.bold ~= nil end)
tap(H.centre(radio_rows[2])) -- Author
wait(0.5)
assert(Library.group() == "author", "choosing Author should group by author, got " .. Library.group())
H.tapBack()
wait(1)
shot("library_groups")

-- Drill down into the first group
local group_rows = H.find(shell[1], function(w) return w.spec and w.spec.chevron end)
assert(#group_rows >= 2, "expected some authors")
tap(H.centre(group_rows[1]))
wait(1.5)
assert(#shell.pages == 1, "tapping an author should open their books")
shot("library_group_page")
swipe("east", 0.01, 0.5) -- a swipe from the left edge goes back
assert(#shell.pages == 0, "a swipe from the left edge should go back")

-- Back to covers, no groups; search
G_reader_settings:saveSetting("khome_library_group", "none")
G_reader_settings:saveSetting("khome_library_view", "grid")
Library.query = "juliet"
shell:updateTab("library")
wait(1.5)
shot("library_search")
assert(#H.bookWidgets() == 1, "the search should find one book")
Library.query = nil
H.tapToolbar(1)
wait(1)
shot("search_input")
key("Back")
for i = #require("ui/uimanager")._window_stack, 1, -1 do
    local widget = require("ui/uimanager")._window_stack[i].widget
    if widget ~= ui() and widget ~= shell then require("ui/uimanager"):close(widget) end
end
wait(0.5)

-- Quick settings
H.tapStatus()
wait(0.5)
assert(#H.Kit._panels == 1, "tapping the status bar should open Quick settings")
shot("quick_settings")
tap(0.5, 0.97) -- outside the panel
assert(#H.Kit._panels == 0, "a tap outside should close Quick settings")

-- A message, an error and a confirmation
H.Kit.confirm{ text = "Delete “Romeo and Juliet” from this device? This can't be undone.", ok_text = "Delete" }
wait(0.5)
shot("confirm")
H.closePanels()

-- The other tabs
for n, name in ipairs({ "store", "apps", "settings" }) do
    H.tapTab(n + 2)
    assert(shell.current == name, "tab " .. name .. " did not open")
    wait(0.5)
    shot("tab_" .. name)
end
H.tapTab(1)
wait(1)
shot("home_again")
