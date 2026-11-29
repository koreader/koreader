--[[
The Home tab: what you were reading, and what is new.

Top to bottom, each part only when there is something to show:
    Continue reading   one large card: the latest book that is not finished
    Recent             covers of other books from the reading history
    New                the newest books that have not been opened yet
    Collections        names and counts; a tap shows the collection in the Library
    Reading            "Today 25 min · This week 3 h 10 min · 4 books finished"

With no books at all it says so and offers two ways to get some.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local ProgressWidget = require("ui/widget/progresswidget")
local Size = require("ui/size")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local T = require("ffi/util").template
local _ = require("gettext")

local Kit = require("khomekit")
local Books = require("khomeui_books")
local Shell = require("khomeui_shell")
local Library = require("khomeui_library")

local Lib = Books.Library
local floor, max, min = math.floor, math.max, math.min

local Home = {
    MAX_COVERS = 6,
    STATS_MAX_AGE_S = 60,
}

function Home.stats()
    local now = os.time()
    if not Home._stats_at or now - Home._stats_at > Home.STATS_MAX_AGE_S then
        Home._stats = Books.readStats(DataStorage:getSettingsDir() .. "/statistics.sqlite3", now)
        Home._stats_at = now
    end
    local stats = {}
    if Home._stats then
        stats.today, stats.week = Home._stats.today, Home._stats.week
    end
    if Lib.state == "ready" then stats.finished = Lib:finishedCount() end
    return stats
end

--- Everything Home shows, as plain data.
function Home.collect()
    local ReadHistory = require("readhistory")
    local known = {}
    local function bookFor(file)
        if known[file] == nil then known[file] = Lib:bookFor(file) or false end
        return known[file] or nil
    end
    local continue_file, recent_files = Books.pickFromHistory(ReadHistory.hist, function(file)
        local book = bookFor(file)
        return book and book.status or "unread"
    end, Home.MAX_COVERS)

    local data = { recent = {}, new = {}, collections = {} }
    local shown = {}
    data.continue = continue_file and bookFor(continue_file)
    if data.continue then shown[data.continue.file] = true end
    for _i, file in ipairs(recent_files) do
        local book = bookFor(file)
        if book then
            table.insert(data.recent, book)
            shown[file] = true
        end
    end
    data.scanning = Lib.state ~= "ready"
    if not data.scanning then
        data.new = Books.pickNew(Lib.books, Home.MAX_COVERS, shown)
    end
    for _i, coll in ipairs(Lib:collections()) do
        if coll.count > 0 then table.insert(data.collections, coll) end
    end
    data.stats_line = Books.statsLine(Home.stats())
    data.empty = not data.continue and #data.recent == 0 and #data.new == 0
        and (data.scanning or #Lib.books == 0)

    -- What is on screen, in one string: Home is only drawn again when this changes.
    local parts = { data.continue and (data.continue.file .. Books.progressText(data.continue)) or "-" }
    for _i, book in ipairs(data.recent) do parts[#parts + 1] = book.file .. (book.title or "") end
    parts[#parts + 1] = "|"
    for _i, book in ipairs(data.new) do parts[#parts + 1] = book.file .. (book.title or "") end
    parts[#parts + 1] = "|"
    for _i, coll in ipairs(data.collections) do parts[#parts + 1] = coll.name .. coll.count end
    parts[#parts + 1] = data.stats_line or ""
    parts[#parts + 1] = data.empty and (data.scanning and "scanning" or "empty") or ""
    data.signature = table.concat(parts, "\n")
    return data
end

local function heading(text, width)
    local pad = Kit.pad()
    return HorizontalGroup:new{
        HorizontalSpan:new{ width = pad },
        Kit.text(text, "heading", { width = width - 2 * pad }),
    }
end

local function bookActions(shell, book)
    return function() Library.openBook(shell, book) end, function() Library.bookSheet(shell, book) end
end

-- The big card: cover, title, author, how far along.
local function continueCard(shell, book, width, height)
    local pad = Kit.pad()
    local border = Size.border.thick
    local inner_w = width - 2 * border - 2 * pad
    local inner_h = height - 2 * border - 2 * pad
    local cover_h = inner_h
    local cover_w = floor(cover_h / 1.5)
    local text_w = max(1, inner_w - cover_w - pad)

    local percent = max(0, min(1, book.percent or 0))
    local progress = VerticalGroup:new{
        align = "left",
        ProgressWidget:new{
            width = text_w, height = max(4, floor(pad / 2)), percentage = percent,
            margin_h = 0, margin_v = 0, radius = 0, bordersize = Size.border.default,
            fillcolor = Blitbuffer.COLOR_BLACK,
        },
        VerticalSpan:new{ width = floor(pad / 3) },
        Kit.text(Books.progressText(book), "small", { width = text_w }),
    }
    local authors = Books.authorsLine(book)
    local author_widget = authors and Kit.text(authors, "body", { width = text_w })
    local used = progress:getSize().h + pad + (author_widget and author_widget:getSize().h or 0)
    local line_h = Kit.text("Ag", "title"):getSize().h
    local title_lines = max(1, min(3, floor((inner_h - used) / line_h)))
    local text = VerticalGroup:new{
        align = "left",
        Kit.text(book.title, "title", { wrap = true, max_lines = title_lines, width = text_w }),
    }
    if author_widget then table.insert(text, author_widget) end
    table.insert(text, VerticalSpan:new{ width = pad })
    table.insert(text, progress)

    local on_tap, on_hold = bookActions(shell, book)
    return Kit.tappable{
        FrameContainer:new{
            width = width, height = height, padding = pad, margin = 0, bordersize = border,
            radius = floor(Kit.touch_size() / 8), background = Blitbuffer.COLOR_WHITE,
            HorizontalGroup:new{
                align = "center",
                Kit.cover{ book = book, width = cover_w, height = cover_h },
                HorizontalSpan:new{ width = pad },
                LeftContainer:new{ dimen = Geom:new{ w = text_w, h = inner_h }, text },
            },
        },
        on_tap = on_tap, on_hold = on_hold,
    }
end

local function coverRow(shell, books, width, cover_h)
    local pad = Kit.pad()
    local cover_w = floor(cover_h / 1.5)
    local fits = max(1, floor((width - pad) / (cover_w + pad)))
    local row = HorizontalGroup:new{ align = "top", HorizontalSpan:new{ width = pad } }
    for i = 1, min(fits, #books) do
        local book = books[i]
        local on_tap, on_hold = bookActions(shell, book)
        table.insert(row, Kit.tappable{
            Kit.cover{ book = book, width = cover_w, height = cover_h },
            on_tap = on_tap, on_hold = on_hold,
        })
        table.insert(row, HorizontalSpan:new{ width = pad })
    end
    return row
end

-- Collection names with counts, as many as fit; "More" opens the Library grouped by collection.
local function collectionButtons(shell, collections, width)
    local pad = Kit.pad()
    local row = HorizontalGroup:new{ align = "center", HorizontalSpan:new{ width = pad } }
    local more = Kit.button{
        text = _("More"), role = "small",
        on_tap = function()
            G_reader_settings:saveSetting("khome_library_group", "collection")
            Library.query = nil
            shell:showTab("library")
        end,
    }
    local room = width - 2 * pad
    local placed = 0
    for i, coll in ipairs(collections) do
        local button = Kit.button{
            text = T(_("%1 (%2)"), coll.title, coll.count), role = "small",
            on_tap = function() Library.openCollection(shell, coll.name) end,
        }
        local need = button:getSize().w + pad
        local reserve = i < #collections and (more:getSize().w + pad) or 0
        if need + reserve > room then
            button:free()
            break
        end
        table.insert(row, button)
        table.insert(row, HorizontalSpan:new{ width = pad })
        room = room - need
        placed = placed + 1
    end
    if placed < #collections then
        table.insert(row, more)
    else
        more:free()
    end
    return row
end

local function emptyState(shell, data, width, height)
    local pad = Kit.pad()
    local button_w = min(width - 6 * pad, Kit.mm(80))
    local group = VerticalGroup:new{ align = "center" }
    if data.scanning then
        table.insert(group, Kit.text(_("Looking for books…"), "body",
            { wrap = true, align = "center", width = width - 6 * pad }))
    else
        table.insert(group, Kit.text(_("Welcome"), "title"))
        table.insert(group, VerticalSpan:new{ width = pad })
        table.insert(group, Kit.text(_("There are no books here yet. Add your first one to start reading."), "body",
            { wrap = true, align = "center", width = width - 6 * pad }))
        -- Someone coming from the Kindle's own interface may wonder where their books went.
        local note = Books.kindleStoreNote(Lib.kindle_store)
        if note then
            table.insert(group, VerticalSpan:new{ width = pad })
            table.insert(group, Kit.text(note, "small", { wrap = true, align = "center", width = width - 6 * pad }))
        end
        table.insert(group, VerticalSpan:new{ width = 2 * pad })
        table.insert(group, Kit.button{
            text = _("Send books over Wi-Fi"), primary = true, width = button_w,
            on_tap = Library.sendOverWifi,
        })
        table.insert(group, VerticalSpan:new{ width = pad })
        table.insert(group, Kit.button{
            text = _("Visit the store"), width = button_w,
            on_tap = function() shell:showTab("store") end,
        })
    end
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = height }, group }
end

function Home.build(shell, width, height)
    local data = Home.collect()
    Home.signature = data.signature
    if data.empty then return emptyState(shell, data, width, height) end

    local pad = Kit.pad()
    local ts = Kit.touch_size()
    local heading_h = Kit.text("Ag", "heading"):getSize().h + floor(pad / 2)
    local small_h = Kit.text("Ag", "small"):getSize().h
    local cover_rows = (#data.recent > 0 and 1 or 0) + (#data.new > 0 and 1 or 0)

    -- What the fixed parts take; the rest is shared by the card and the cover rows.
    local fixed = pad
    if data.continue then fixed = fixed + heading_h + pad end
    fixed = fixed + cover_rows * (heading_h + pad)
    if #data.collections > 0 then fixed = fixed + heading_h + ts + pad end
    if data.stats_line then fixed = fixed + small_h + 2 * pad end
    local room = max(ts, height - fixed)

    local card_h, cover_h = 0, 0
    if data.continue then
        local share = cover_rows == 0 and 1 or (cover_rows == 1 and 0.5 or 0.38)
        card_h = max(floor(ts * 1.6), min(floor(room * share), floor(width * 0.42)))
    end
    if cover_rows > 0 then
        cover_h = floor((room - card_h) / cover_rows)
        -- Never so tall that fewer than four fit side by side.
        local widest = floor((width - 5 * pad) / 4)
        cover_h = max(floor(ts * 1.5), min(cover_h, floor(widest * 1.5)))
    end

    local group = VerticalGroup:new{ align = "left", VerticalSpan:new{ width = pad } }
    local function section(title, widget)
        table.insert(group, heading(title, width))
        table.insert(group, VerticalSpan:new{ width = floor(pad / 2) })
        table.insert(group, widget)
        table.insert(group, VerticalSpan:new{ width = pad })
    end
    if data.continue then
        section(_("Continue reading"), HorizontalGroup:new{
            HorizontalSpan:new{ width = pad },
            continueCard(shell, data.continue, width - 2 * pad, card_h),
        })
    end
    if #data.recent > 0 then section(_("Recent"), coverRow(shell, data.recent, width, cover_h)) end
    if #data.new > 0 then section(_("New"), coverRow(shell, data.new, width, cover_h)) end
    if #data.collections > 0 then
        section(_("Collections"), collectionButtons(shell, data.collections, width))
    end
    if data.stats_line then
        table.insert(group, Kit.line(width, Size.line.medium, Blitbuffer.COLOR_GRAY))
        table.insert(group, VerticalSpan:new{ width = floor(pad / 2) })
        table.insert(group, HorizontalGroup:new{
            HorizontalSpan:new{ width = pad },
            Kit.text(T(_("Reading: %1"), data.stats_line), "small", { width = width - 2 * pad }),
        })
    end
    return group
end

-- The library finished looking, or details of books arrived: draw Home again if
-- what it shows has changed.
Lib:subscribe(function(what)
    if what == "progress" then return end
    if not Shell.shown or Shell.current ~= "home" or Shell:topPage() then return end
    if Home.collect().signature ~= Home.signature then
        Shell:updateTab("home")
    end
end)

Shell:registerTab{
    id = "home",
    title = _("Home"),
    icon = "home",
    order = 10,
    build = Home.build,
    on_show = function() Lib:ensure() end,
}

return Home
