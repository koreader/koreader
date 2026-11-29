--[[
Books: what Home and Library know about the books on the device.

The first half is plain functions over plain tables (tested in
spec/unit/khomeui_books_spec.lua): finding books in a folder, sorting, filtering,
grouping, searching, choosing what Home shows, and wording reading time.

The second half, Books.Library, keeps the list of books in memory: it looks through
the library folder a little at a time so the screen never freezes, and tells its
listeners when the list is ready or has changed.

A book is a table:
    file      full path (never shown to the user)
    name      file name
    format    "EPUB", "PDF"…
    size      bytes
    added     when the file arrived (its modification time)
    title, authors, series, series_index, description   from the book, when known
    has_meta  true once those came from the book itself rather than the file name
    status    "unread", "reading" or "finished"
    percent   0..1 read, or nil
    last_read time it was last open, or nil
--]]

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local Books = {}

-- ----------------------------------------------------------------------------
-- Where the books are

-- Folders at the top of the library folder that hold programs, not books.
Books.SYSTEM_FOLDERS = {
    koreader = true, khome = true, kmc = true, system = true, extensions = true,
    [".active_content_sandbox"] = true, fonts = true, linkfonts = true, linkss = true,
    libkh = true, mrpackages = true, usbnet = true, screensavers = true, kpm = true,
    ["lost+found"] = true, jobman = true, kterm = true, kual = true,
}

--- Should a folder be left out? `depth` is 1 for folders directly in the library folder.
function Books.skipFolder(name, depth)
    if name:sub(1, 1) == "." then return true end
    if name:sub(-4):lower() == ".sdr" then return true end
    if depth == 1 and Books.SYSTEM_FOLDERS[name:lower()] then return true end
    return false
end

function Books.skipFile(name)
    return name:sub(1, 1) == "."
end

-- File types the Kindle Store delivers. Nearly all of them are copy-protected, and
-- khome can't open them: they are counted, so their owner can be told where they went.
Books.KINDLE_STORE_TYPES = { azw = true, azw3 = true, azw4 = true, azw8 = true, kfx = true, tpz = true }

--- Is this a Kindle Store book file (by its name)?
function Books.isKindleStoreFile(name)
    local ext = name:match("%.([%w]+)$")
    return ext ~= nil and Books.KINDLE_STORE_TYPES[ext:lower()] == true
end

--- One sentence about Kindle Store books that can't be opened here, or nil when there are none.
function Books.kindleStoreNote(count)
    if not count or count < 1 then return nil end
    return T(N_("%1 book from the Kindle Store is copy-protected and can't be opened in khome. It is still on the Kindle's own screen.",
        "%1 books from the Kindle Store are copy-protected and can't be opened in khome. They are still on the Kindle's own screen.", count), count)
end

local function isDir(path)
    return lfs.attributes(path, "mode") == "directory"
end

--[[--
The library folder: the home folder chosen in KOReader, else the device's own; on a
Kindle its "documents" folder (where the Kindle keeps books) when there is one.

opts (all optional, for tests): env (KHOME_LIBRARY_DIR), home_dir (the setting),
device_home, is_kindle, is_emulator, fallback (folder to use on a computer when no home
folder was ever chosen), is_dir(path).
--]]
function Books.libraryDir(opts)
    opts = opts or {}
    local is_dir = opts.is_dir or isDir
    local env = opts.env
    if env == nil then env = os.getenv("KHOME_LIBRARY_DIR") end
    if env and env ~= "" and is_dir(env) then return (env:gsub("(.)/+$", "%1")) end

    local Device
    if opts.device_home == nil or opts.is_kindle == nil or opts.is_emulator == nil then
        Device = require("device")
    end
    local setting = opts.home_dir
    if setting == nil and G_reader_settings then setting = G_reader_settings:readSetting("home_dir") end
    local device_home = opts.device_home
    if device_home == nil then device_home = Device.home_dir end
    local is_kindle = opts.is_kindle
    if is_kindle == nil then is_kindle = Device:isKindle() end
    local is_emulator = opts.is_emulator
    if is_emulator == nil then is_emulator = Device:isEmulator() end

    -- On a computer the "device home" is the whole home folder: never look through that
    -- unasked; use the folder the file browser was opened on.
    if is_emulator and not setting then
        device_home = opts.fallback or false
    end
    for _i, home in ipairs({ setting or false, device_home or false }) do
        if type(home) == "string" and home ~= "" then
            if #home > 1 then home = home:gsub("/+$", "") end
            if is_dir(home) then
                if is_kindle and not home:find("/documents$") and is_dir(home .. "/documents") then
                    return home .. "/documents"
                end
                return home
            end
        end
    end
    return nil
end

--[[--
Looks through a folder and everything in it for books, a few entries at a time.

    local scanner = Books.newScanner{ root = dir, is_supported = function(path) return bool end }
    while not scanner:step(200) do end     -- or one step per UI tick
    scanner.books   -- { { file =, name =, size =, added = }, ... }
    scanner.folders -- { [path] = modification time } of every folder looked at

Hidden folders, "*.sdr" folders and system folders are left out.
--]]
function Books.newScanner(opts)
    local scanner = {
        root = (opts.root:gsub("(.)/+$", "%1")),
        is_supported = opts.is_supported,
        max_depth = opts.max_depth or 12,
        attributes = opts.attributes or lfs.attributes,
        dir = opts.dir or lfs.dir,
        books = {},
        folders = {},
        kindle_store = 0, -- Kindle Store files seen that can't be opened here
        entries_seen = 0,
        done = false,
    }
    scanner.queue = { { path = scanner.root, depth = 0 } }

    -- Read one folder: its books are added, its sub-folders queued.
    function scanner:readFolder(item)
        local attr = self.attributes(item.path)
        if not attr or attr.mode ~= "directory" then return 0 end
        self.folders[item.path] = attr.modification or 0
        local ok, iter, dir_obj = pcall(self.dir, item.path)
        if not ok then return 1 end
        local count = 0
        local names = {}
        for name in iter, dir_obj do
            if name ~= "." and name ~= ".." then names[#names + 1] = name end
        end
        table.sort(names)
        for _i, name in ipairs(names) do
            count = count + 1
            local path = item.path .. "/" .. name
            local a = self.attributes(path)
            if a and a.mode == "directory" then
                if item.depth < self.max_depth and not Books.skipFolder(name, item.depth + 1) then
                    table.insert(self.queue, { path = path, depth = item.depth + 1 })
                end
            elseif a and a.mode == "file" then
                if not Books.skipFile(name) then
                    if self.is_supported(path) then
                        table.insert(self.books, {
                            file = path, name = name, size = a.size or 0, added = a.modification or 0,
                        })
                    elseif Books.isKindleStoreFile(name) then
                        self.kindle_store = self.kindle_store + 1
                    end
                end
            end
        end
        return count
    end

    --- Do about `budget` entries of work. Returns true when everything has been looked at.
    function scanner:step(budget)
        budget = budget or 200
        local used = 0
        while used < budget do
            local item = table.remove(self.queue, 1)
            if not item then
                self.done = true
                return true
            end
            used = used + 1 + self:readFolder(item)
        end
        self.entries_seen = self.entries_seen + used
        if #self.queue == 0 then self.done = true end
        return self.done
    end

    return scanner
end

-- ----------------------------------------------------------------------------
-- Describing one book

--- A readable title from a file name: no extension, underscores as spaces.
function Books.titleFromFile(file)
    local name = file:gsub(".*/", "")
    local stem = name:gsub("%.[^.]+$", "")
    if stem == "" then stem = name end
    stem = stem:gsub("_", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return stem
end

function Books.formatFromFile(file)
    local ext = file:match("%.([^./]+)$")
    if not ext then return "" end
    -- "book.kepub.epub" and friends are still EPUB
    return ext:upper()
end

--- khome's three states, from KOReader's own record of a book.
-- `info` is what BookList.getBookInfo returns: { been_opened, status, percent_finished }.
function Books.statusOf(info)
    if not info or not info.been_opened then return "unread" end
    if info.status == "complete" then return "finished" end
    if (info.percent_finished or 0) <= 0 and info.status ~= "abandoned" then return "unread" end
    return "reading"
end

--- Fill in a book's title, authors and series from cached details (or the file name).
function Books.applyMeta(book, meta)
    if meta and not meta.ignore_meta and (meta.title or meta.authors or meta.series) then
        book.title = meta.title and meta.title ~= "" and meta.title or Books.titleFromFile(book.file)
        book.authors = meta.authors and meta.authors ~= "" and meta.authors or nil
        book.series = meta.series and meta.series ~= "" and meta.series or nil
        book.series_index = tonumber(meta.series_index)
        book.description = meta.description
        book.has_meta = true
    else
        book.title = book.title or Books.titleFromFile(book.file)
        book.description = meta and meta.description or book.description
        book.has_meta = meta ~= nil
    end
    book.format = book.format or Books.formatFromFile(book.file)
    return book
end

--- Authors as one line ("Jane Austen, Seth Grahame-Smith"); KOReader keeps one per line.
function Books.authorsLine(book)
    if not book.authors or book.authors == "" then return nil end
    return (book.authors:gsub("%s*\n%s*", ", "))
end

function Books.authorList(book)
    local list = {}
    if book.authors then
        for author in book.authors:gmatch("[^\n]+") do
            author = author:gsub("^%s+", ""):gsub("%s+$", "")
            if author ~= "" then list[#list + 1] = author end
        end
    end
    return list
end

--- "42% read", "Finished", "New".
function Books.progressText(book)
    if book.status == "finished" then return _("Finished") end
    if book.status == "unread" then return _("New") end
    local percent = math.floor((book.percent or 0) * 100 + 0.5)
    if percent < 1 then percent = 1 end
    if percent > 99 then percent = 99 end
    return T(_("%1% read"), percent)
end

function Books.sizeText(bytes)
    bytes = tonumber(bytes) or 0
    if bytes >= 1024 * 1024 * 1024 then
        return T(_("%1 GB"), string.format("%.1f", bytes / (1024 * 1024 * 1024)))
    elseif bytes >= 1024 * 1024 then
        return T(_("%1 MB"), string.format("%.1f", bytes / (1024 * 1024)))
    elseif bytes >= 1024 then
        return T(_("%1 KB"), math.floor(bytes / 1024 + 0.5))
    end
    return T(N_("1 byte", "%1 bytes", bytes), bytes)
end

function Books.countText(n)
    return T(N_("1 book", "%1 books", n), n)
end

-- ----------------------------------------------------------------------------
-- Sorting, filtering, searching, grouping

Books.SORTS = { "recent", "title", "author", "added" }
Books.FILTERS = { "all", "unread", "reading", "finished" }
Books.GROUPS = { "none", "author", "series", "collection" }

local function lower(s)
    return (s or ""):lower()
end

local function byTitle(a, b)
    local ta, tb = lower(a.title), lower(b.title)
    if ta ~= tb then return ta < tb end
    return a.file < b.file
end

local comparators = {
    title = byTitle,
    author = function(a, b)
        local aa, ab = lower(a.authors), lower(b.authors)
        if aa ~= ab then
            if aa == "" then return false end -- no author: last
            if ab == "" then return true end
            return aa < ab
        end
        local sa, sb = lower(a.series), lower(b.series)
        if sa ~= sb then return sa < sb end
        local ia, ib = a.series_index or 0, b.series_index or 0
        if ia ~= ib then return ia < ib end
        return byTitle(a, b)
    end,
    added = function(a, b)
        if (a.added or 0) ~= (b.added or 0) then return (a.added or 0) > (b.added or 0) end
        return byTitle(a, b)
    end,
    recent = function(a, b)
        local ra, rb = a.last_read or 0, b.last_read or 0
        if ra ~= rb then return ra > rb end
        if (a.added or 0) ~= (b.added or 0) then return (a.added or 0) > (b.added or 0) end
        return byTitle(a, b)
    end,
    series = function(a, b)
        local ia, ib = a.series_index or math.huge, b.series_index or math.huge
        if ia ~= ib then return ia < ib end
        return byTitle(a, b)
    end,
}

--- A sorted copy. mode: "recent" (last read first), "title", "author", "added" (newest first).
function Books.sort(list, mode)
    local out = {}
    for i, book in ipairs(list) do out[i] = book end
    table.sort(out, comparators[mode] or comparators.recent)
    return out
end

--- Books with a reading state. filter: "all", "unread", "reading", "finished".
function Books.filter(list, filter)
    if not filter or filter == "all" then
        local out = {}
        for i, book in ipairs(list) do out[i] = book end
        return out
    end
    local out = {}
    for _i, book in ipairs(list) do
        if book.status == filter then out[#out + 1] = book end
    end
    return out
end

--- Books whose title, author or file name contains every word of `query` (any case).
function Books.search(list, query)
    local words = {}
    for word in lower(query):gmatch("%S+") do words[#words + 1] = word end
    local out = {}
    if #words == 0 then
        for i, book in ipairs(list) do out[i] = book end
        return out
    end
    for _i, book in ipairs(list) do
        local hay = lower(book.title) .. "\n" .. lower(book.authors) .. "\n" .. lower(book.name)
            .. "\n" .. lower(book.series)
        local hit = true
        for _j, word in ipairs(words) do
            if not hay:find(word, 1, true) then
                hit = false
                break
            end
        end
        if hit then out[#out + 1] = book end
    end
    return out
end

--[[--
Books in groups. by: "author", "series" or "collection".
`collections` (for "collection") is { { name =, title =, files = { [path] = true } }, ... }.
Returns { { key =, title =, books = {...}, other = true|nil }, ... } sorted by title, with
the "everything else" group (no author, not in a series…) last. Empty groups are left out.
--]]
function Books.group(list, by, collections)
    local groups, index = {}, {}
    local function add(key, title, book)
        local g = index[key]
        if not g then
            g = { key = key, title = title, books = {} }
            index[key] = g
            groups[#groups + 1] = g
        end
        g.books[#g.books + 1] = book
    end
    local other = { key = "", books = {}, other = true }
    if by == "author" then
        other.title = _("Unknown author")
        for _i, book in ipairs(list) do
            local authors = Books.authorList(book)
            if #authors == 0 then
                other.books[#other.books + 1] = book
            else
                for _j, author in ipairs(authors) do add(lower(author), author, book) end
            end
        end
    elseif by == "series" then
        other.title = _("Not in a series")
        for _i, book in ipairs(list) do
            if book.series and book.series ~= "" then
                add(lower(book.series), book.series, book)
            else
                other.books[#other.books + 1] = book
            end
        end
    elseif by == "collection" then
        other.title = _("Not in a collection")
        local placed = {}
        for _i, coll in ipairs(collections or {}) do
            for _j, book in ipairs(list) do
                if coll.files[book.file] then
                    add(coll.name, coll.title or coll.name, book)
                    placed[book.file] = true
                end
            end
        end
        for _i, book in ipairs(list) do
            if not placed[book.file] then other.books[#other.books + 1] = book end
        end
    else
        return { { key = "", title = _("All books"), books = Books.filter(list, "all") } }
    end
    table.sort(groups, function(a, b)
        local ta, tb = lower(a.title), lower(b.title)
        if ta ~= tb then return ta < tb end
        return a.key < b.key
    end)
    if by == "series" then
        for _i, g in ipairs(groups) do table.sort(g.books, comparators.series) end
    end
    if #other.books > 0 then groups[#groups + 1] = other end
    return groups
end

-- ----------------------------------------------------------------------------
-- What Home shows

--[[--
Pick "continue reading" and "recent" from the reading history.

`history` is ReadHistory.hist: { { file =, time =, dim = true if the file is gone }, ... },
newest first. `status_of(file)` answers "unread", "reading" or "finished".
Returns continue_file (the newest book that is not finished, or nil) and a list of up
to `max_recent` other files, newest first.
--]]
function Books.pickFromHistory(history, status_of, max_recent)
    max_recent = max_recent or 6
    local continue_file
    local recent, seen = {}, {}
    for _i, item in ipairs(history or {}) do
        if item.file and not item.dim and not seen[item.file] then
            seen[item.file] = true
            if not continue_file and status_of(item.file) ~= "finished" then
                continue_file = item.file
            elseif #recent < max_recent then
                recent[#recent + 1] = item.file
            end
        end
    end
    return continue_file, recent
end

--- The newest books that have never been opened, newest first.
function Books.pickNew(list, max_new, exclude)
    local out = {}
    for _i, book in ipairs(Books.sort(list, "added")) do
        if #out >= (max_new or 6) then break end
        if book.status == "unread" and not book.last_read and not (exclude and exclude[book.file]) then
            out[#out + 1] = book
        end
    end
    return out
end

-- ----------------------------------------------------------------------------
-- Reading time

--- "25 min", "3 h 10 min", "2 h".
function Books.formatDuration(seconds)
    local minutes = math.floor((tonumber(seconds) or 0) / 60)
    if minutes < 60 then return T(_("%1 min"), minutes) end
    local hours = math.floor(minutes / 60)
    minutes = minutes % 60
    if minutes == 0 then return T(_("%1 h"), hours) end
    return T(_("%1 h %2 min"), hours, minutes)
end

--- "Today 25 min · This week 3 h 10 min · 4 books finished", or nil when there is nothing to say.
-- stats: { today = seconds, week = seconds, finished = count }; any may be nil.
function Books.statsLine(stats)
    if not stats then return nil end
    local parts = {}
    local today, week, finished = tonumber(stats.today), tonumber(stats.week), tonumber(stats.finished)
    if today and week and (today > 0 or week > 0) then
        parts[#parts + 1] = T(_("Today %1"), Books.formatDuration(today))
        parts[#parts + 1] = T(_("This week %1"), Books.formatDuration(week))
    end
    if finished and finished > 0 then
        parts[#parts + 1] = T(N_("1 book finished", "%1 books finished", finished), finished)
    end
    if #parts == 0 then return nil end
    return table.concat(parts, " · ")
end

--- Start of today and of this week (Monday), as times, for a given `now`.
function Books.periodStarts(now)
    now = now or os.time()
    local d = os.date("*t", now)
    local today = os.time{ year = d.year, month = d.month, day = d.day, hour = 0, min = 0, sec = 0 }
    local since_monday = (d.wday + 5) % 7 -- wday: 1 = Sunday
    local week = os.time{ year = d.year, month = d.month, day = d.day - since_monday, hour = 0, min = 0, sec = 0 }
    return today, week
end

--- Reading time from the statistics database: { today = seconds, week = seconds }, or
-- nil when there is no database (the statistics plugin is off) or it cannot be read.
function Books.readStats(db_path, now)
    if not db_path or lfs.attributes(db_path, "mode") ~= "file" then return nil end
    local ok, result = pcall(function()
        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(db_path, "ro")
        local today_start, week_start = Books.periodStarts(now)
        local function total(since)
            local stmt = conn:prepare("SELECT sum(duration) FROM page_stat_data WHERE start_time >= ?;")
            local row = stmt:reset():bind(since):step()
            local value = row and tonumber(row[1]) or 0
            stmt:close()
            return value
        end
        local good, stats = pcall(function()
            return { today = total(today_start), week = total(week_start) }
        end)
        conn:close()
        if not good then error(stats) end
        return stats
    end)
    if ok then return result end
    logger.dbg("khomeui: reading statistics failed:", result)
    return nil
end

-- ----------------------------------------------------------------------------
-- The library in memory

local Library = {
    state = "idle",     -- "idle" (never looked), "scanning", "ready"
    books = {},
    by_file = {},
    root = nil,
    folders = {},       -- folder -> modification time when we last looked
    listeners = {},
    stale = true,
    found = 0,          -- books found so far while scanning
    STEP_BUDGET = 150,  -- folder entries per tick
    ENRICH_BUDGET = 40, -- books per tick
}
Books.Library = Library

-- KOReader things, looked up when first needed (so the plain functions above can be
-- loaded on their own).
local function deps()
    if not Library._deps then
        Library._deps = {
            UIManager = require("ui/uimanager"),
            BookList = require("ui/widget/booklist"),
            DocumentRegistry = require("document/documentregistry"),
            ReadHistory = require("readhistory"),
            Kit = require("khomekit"),
        }
    end
    return Library._deps
end

function Library:subscribe(fn)
    table.insert(self.listeners, fn)
end

function Library:emit(what, ...)
    for _i, fn in ipairs(self.listeners) do
        local ok, err = pcall(fn, what, ...)
        if not ok then logger.warn("khomeui: library listener failed:", err) end
    end
end

function Library:dir()
    local fallback
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    if FileManager and FileManager.instance and FileManager.instance.file_chooser then
        fallback = FileManager.instance.file_chooser.path
    end
    fallback = fallback or (G_reader_settings and G_reader_settings:readSetting("lastdir"))
    return Books.libraryDir{ fallback = fallback }
end

--- Has anything changed on disk since we last looked?
function Library:changedOnDisk()
    if self.root ~= self:dir() then return true end
    for folder, mtime in pairs(self.folders) do
        if lfs.attributes(folder, "modification") ~= mtime then return true end
    end
    return false
end

function Library:markStale()
    self.stale = true
end

--- Make sure the list is current; starts looking if it is not. Returns true when ready now.
function Library:ensure()
    if self.state == "scanning" then return false end
    if self.state == "ready" and not self.stale and not self:changedOnDisk() then
        return true
    end
    self:scan()
    return false
end

function Library:historyTimes()
    local times = {}
    for _i, item in ipairs(deps().ReadHistory.hist or {}) do
        if item.file and not times[item.file] then times[item.file] = item.time end
    end
    return times
end

--- Fill in one book from what KOReader knows (reading state, cached details).
function Library:describe(book, history_times)
    local d = deps()
    local info = d.BookList.getBookInfo(book.file)
    book.status = Books.statusOf(info)
    book.percent = info and info.percent_finished or nil
    book.last_read = history_times and history_times[book.file] or book.last_read
    Books.applyMeta(book, d.Kit.bookInfo(book.file))
    return book
end

--- A book record for any file, in the library or not (Home's history may point elsewhere).
function Library:bookFor(file)
    local book = self.by_file[file]
    if book then return book end
    local attr = lfs.attributes(file)
    if not attr or attr.mode ~= "file" then return nil end
    book = { file = file, name = file:gsub(".*/", ""), size = attr.size, added = attr.modification }
    return self:describe(book, self:historyTimes())
end

--- Reading states change while reading: read them again (cheap: KOReader caches them).
function Library:refreshStates()
    if self.state ~= "ready" then return end
    local times = self:historyTimes()
    local d = deps()
    for _i, book in ipairs(self.books) do
        local info = d.BookList.getBookInfo(book.file)
        book.status = Books.statusOf(info)
        book.percent = info and info.percent_finished or nil
        book.last_read = times[book.file]
    end
end

function Library:finishedCount()
    local n = 0
    for _i, book in ipairs(self.books) do
        if book.status == "finished" then n = n + 1 end
    end
    return n
end

function Library:scan()
    local d = deps()
    self.generation = (self.generation or 0) + 1
    local generation = self.generation
    self.stale = false
    self.state = "scanning"
    self.found = 0
    local root = self:dir()
    self.root = root
    if not root then
        self.books, self.by_file, self.folders = {}, {}, {}
        self.state = "ready"
        self:emit("ready")
        return
    end
    local scanner = Books.newScanner{
        root = root,
        is_supported = function(path) return d.DocumentRegistry:hasProvider(path) end,
    }
    local times = self:historyTimes()
    local described = 0
    local last_progress = 0
    local function tick()
        if generation ~= self.generation then return end -- a newer scan took over
        if not scanner.done then
            scanner:step(self.STEP_BUDGET)
            self.found = #scanner.books
        else
            local stop = math.min(#scanner.books, described + self.ENRICH_BUDGET)
            for i = described + 1, stop do
                self:describe(scanner.books[i], times)
            end
            described = stop
            if described >= #scanner.books then
                self:finishScan(scanner)
                return
            end
        end
        if self.found - last_progress >= 25 then
            last_progress = self.found
            self:emit("progress", self.found)
        end
        d.UIManager:scheduleIn(0.01, tick)
    end
    d.UIManager:nextTick(tick)
end

function Library:finishScan(scanner)
    local d = deps()
    self.books = scanner.books
    self.folders = scanner.folders
    self.kindle_store = scanner.kindle_store or 0
    self.by_file = {}
    local missing = {}
    for _i, book in ipairs(self.books) do
        self.by_file[book.file] = book
        if not book.has_meta then missing[#missing + 1] = book.file end
    end
    self.state = "ready"
    if not self._subscribed then
        self._subscribed = true
        d.Kit.Covers.subscribe(function(file, info) self:onBookInfo(file, info) end)
    end
    -- Titles and authors of books nobody has looked at yet arrive in the background.
    d.Kit.Covers.setBacklog(missing)
    self:emit("ready")
end

-- Details of a book arrived from the background job.
function Library:onBookInfo(file, info)
    local book = self.by_file[file]
    if not book or not info then return end
    local before = (book.title or "") .. "\n" .. (book.authors or "") .. "\n" .. (book.series or "")
    Books.applyMeta(book, info)
    local after = (book.title or "") .. "\n" .. (book.authors or "") .. "\n" .. (book.series or "")
    if before ~= after then
        self.details_changed = true
        -- Tell listeners once things have settled, not once per book.
        local d = deps()
        if not self._change_task then
            self._change_task = function()
                self._change_task = nil
                if self.details_changed then
                    self.details_changed = false
                    self:emit("details")
                end
            end
            d.UIManager:scheduleIn(3, self._change_task)
        end
    end
end

--- Forget a book that was deleted.
function Library:remove(file)
    self.by_file[file] = nil
    for i = #self.books, 1, -1 do
        if self.books[i].file == file then table.remove(self.books, i) end
    end
    -- The folder's time changed with the deletion; remember the new one.
    local folder = file:match("(.*)/")
    if folder and self.folders[folder] then
        self.folders[folder] = lfs.attributes(folder, "modification")
    end
end

--- Collections for grouping and for Home: { { name =, title =, files = {...}, count = }, ... }.
function Library:collections()
    local ok, ReadCollection = pcall(require, "readcollection")
    if not ok or not ReadCollection.coll then return {} end
    local out = {}
    for name, coll in pairs(ReadCollection.coll) do
        local files, count = {}, 0
        for file in pairs(coll) do
            files[file] = true
            count = count + 1
        end
        local order = ReadCollection.coll_settings and ReadCollection.coll_settings[name]
            and ReadCollection.coll_settings[name].order or 0
        out[#out + 1] = {
            name = name,
            title = name == ReadCollection.default_collection_name and _("Favorites") or name,
            files = files, count = count, order = order,
        }
    end
    table.sort(out, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.name < b.name
    end)
    return out
end

return Books
