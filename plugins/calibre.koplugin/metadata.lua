--[[--
This module implements functions for loading, saving and editing calibre metadata files.

Calibre uses JSON to store metadata on device after each wired transfer.
In wireless transfers calibre sends the same metadata to the client, which is in charge
of storing it.

@module koplugin.calibre.metadata
--]]--

local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local rapidjson = require("rapidjson")
local logger = require("logger")
local util = require("util")
local time = require("ui/time")

local used_metadata = {
    "uuid",
    "lpath",
    "last_modified",
    "size",
    "title",
    "authors",
    "author_sort",
    "tags",
    "series",
    "series_index"
}

-- The search metadata cache requires an even smaller subset
local search_used_metadata = {
    "lpath",
    "size",
    "title",
    "authors",
    "tags",
    "series",
    "series_index"
}

local function slim(book, is_search)
    local slim_book = rapidjson.object({})
    for _, k in ipairs(is_search and search_used_metadata or used_metadata) do
        if k == "tags" or k == "authors" then
            slim_book[k] = book[k] or rapidjson.array({})
        else
            slim_book[k] = book[k] or rapidjson.null
        end
    end
    -- marks entries created by scan(): calibre has not read their real metadata yet.
    -- Only stored when set, and it disappears when calibre sends the real metadata.
    if book._stub_ then
        slim_book._stub_ = true
    end
    return slim_book
end

--- find calibre files for a given dir
local function findCalibreFiles(dir)
    local function existOrLast(file)
        local options = { file, "." .. file }
        for _, option in ipairs(options) do
            local fullname = dir .. "/" .. option
            if util.fileExists(fullname) then
                return true, fullname
            end
        end
        -- nothing found: default to the visible name
        return false, dir .. "/" .. file
    end
    local ok_meta, file_meta = existOrLast("metadata.calibre")
    local ok_drive, file_drive = existOrLast("driveinfo.calibre")
    return ok_meta, ok_drive, file_meta, file_drive
end

-- Entries added by scan() carry a _stub_ marker until calibre sends their real metadata.
-- rapidjson.load_calibre only keeps known keys, so the marked lpaths are kept in a sidecar file.
local STUBS_FILE = ".stubs.koreader"

-- true when path is base or lies below it (compares realpath'd, "/"-normalized values)
local function isInside(path, base)
    path = (ffiUtil.realpath(path) or path):gsub("/+$", "")
    base = (ffiUtil.realpath(base) or base):gsub("/+$", "")
    return path == base or path:sub(1, #base + 1) == base .. "/"
end

-- folder the connect-time scan walks: home_dir if requested and usable, else inbox_dir
local function scanRoot(inbox_dir, home_dir, home_only)
    if not home_only or not home_dir or home_dir == "" then
        return inbox_dir
    end
    if lfs.attributes(home_dir, "mode") ~= "directory" or not isInside(home_dir, inbox_dir) then
        return inbox_dir
    end
    return home_dir
end

local CalibreMetadata = {
    -- info about the library itself. It should
    -- hold a table with the contents of "driveinfo.calibre"
    drive = rapidjson.array({}),
    -- info about the books in this library. It should
    -- hold a table with the contents of "metadata.calibre"
    books = rapidjson.array({}),
    isInside = isInside,
    scanRoot = scanRoot,
}

--- loads driveinfo from JSON file
function CalibreMetadata:loadDeviceInfo(file)
    if not file then file = self.driveinfo end
    local json, err = rapidjson.load(file)
    if not json then
        logger.warn("Unable to load device info from JSON file:", err)
        return {}
    end
    return json
end

-- saves driveinfo to JSON file
function CalibreMetadata:saveDeviceInfo(arg)
    -- keep previous device name. This allow us to identify the calibre driver used.
    -- "Folder" is used by connect to folder
    -- "KOReader" is used by smart device app
    -- "Amazon", "Kobo", "Bq" ... are used by platform device drivers
    local previous_name = self.drive.device_name
    self.drive = arg
    if previous_name then
        self.drive.device_name = previous_name
    end
    rapidjson.dump(self.drive, self.driveinfo)
end

-- loads books' metadata from JSON file
function CalibreMetadata:loadBookList()
    local attr = lfs.attributes(self.metadata)
    if not attr then
        logger.warn("Unable to get file attributes from JSON file:", self.metadata)
        return rapidjson.array({})
    end
    local valid = attr.mode == "file" and attr.size > 0
    if not valid then
        logger.warn("File is invalid", self.metadata)
        return rapidjson.array({})
    end
    local books, err = rapidjson.load_calibre(self.metadata)
    if not books then
        logger.warn(string.format("Unable to load library from json file %s: \n%s",
            self.metadata, err))
        return rapidjson.array({})
    end
    return books
end

-- saves books' metadata to JSON file
function CalibreMetadata:saveBookList()
    local file = self.metadata
    local books = self.books
    rapidjson.dump(books, file, { pretty = true })
    self:saveStubs()
end

-- saves the lpaths of stub entries, or removes the file when there are none
function CalibreMetadata:saveStubs()
    if not self.path then return end
    local file = self.path .. "/" .. STUBS_FILE
    local stubs = rapidjson.array({})
    for _, book in ipairs(self.books) do
        if book._stub_ then
            table.insert(stubs, book.lpath)
        end
    end
    if #stubs > 0 then
        rapidjson.dump(stubs, file)
    elseif util.fileExists(file) then
        os.remove(file)
    end
end

-- restores the _stub_ marker of the entries listed in the sidecar file
function CalibreMetadata:loadStubs()
    local file = self.path .. "/" .. STUBS_FILE
    if not util.fileExists(file) then return end
    local ok, stubs = pcall(rapidjson.load, file)
    if not ok or type(stubs) ~= "table" then
        logger.warn("Unable to load calibre stub list", file)
        return
    end
    local set = {}
    for _, lpath in ipairs(stubs) do
        if type(lpath) == "string" then
            set[lpath] = true
        end
    end
    for _, book in ipairs(self.books) do
        if set[book.lpath] then
            book._stub_ = true
        end
    end
end

-- add a book to our books table
function CalibreMetadata:addBook(book)
    -- prevent duplicate entries
    if not self:updateBook(book) then
        table.insert(self.books, #self.books + 1, slim(book))
    end
end

-- update a book in our books table if exists
function CalibreMetadata:updateBook(book)
    local _, index = self:getBookUuid(book.lpath)
    if index then
        self.books[index] = slim(book)
        return true
    end
    return false
end

-- remove a book from our books table
function CalibreMetadata:removeBook(lpath)
    local function drop_lpath(t, i, j)
        return t[i].lpath ~= lpath
    end
    util.arrayRemove(self.books, drop_lpath)
end

-- gets the uuid and index of a book from its path
function CalibreMetadata:getBookUuid(lpath)
    for index, book in ipairs(self.books) do
        if book.lpath == lpath then
            return book.uuid, index
        end
    end
    return "none"
end

-- gets the book id at the given index
function CalibreMetadata:getBookId(index)
    local book = {}
    book.priKey = index
    for _, key in ipairs({"uuid", "lpath", "last_modified"}) do
        book[key] = self.books[index][key]
    end
    return book
end

-- gets the book metadata at the given index
function CalibreMetadata:getBookMetadata(index)
    return self.books[index]
end

-- removes deleted books from table
function CalibreMetadata:prune()
    local count = 0
    local function keep_existing(t, i, j)
        local path = self.path .. "/" .. t[i].lpath
        if util.fileExists(path) then
            return true
        end
        logger.dbg("prunning book from DB at index", i, "path", path)
        count = count + 1
        return false
    end
    util.arrayRemove(self.books, keep_existing)
    if count > 0 then
        self:saveBookList()
    end
    return count
end

-- adds an entry for each supported ebook in the scan folder that is not listed yet.
-- Title and authors come from what KOReader already knows about the book, otherwise the
-- entry is a stub (file name as title) and calibre is asked to read the file. No file is opened.
function CalibreMetadata:scan()
    local start_time = time.now()
    -- required here so loading this module (e.g. for search) doesn't pull in the UI
    local FileChooser = require("ui/widget/filechooser")
    local data_dir = ffiUtil.realpath(require("datastorage"):getDataDir())
    local random = require("random")

    local exts = {}
    for _, ext in ipairs(require("extensions"):get()) do
        exts[ext:lower()] = true
    end
    local known = {}
    for _, book in ipairs(self.books) do
        known[book.lpath] = true
    end

    local home_only = G_reader_settings:nilOrTrue("calibre_wireless_scan_home_only")
    local root = scanRoot(self.path, G_reader_settings:readSetting("home_dir"), home_only)
    -- lpath is always relative to the library folder, even when scanning only home_dir
    local base = (ffiUtil.realpath(self.path) or self.path):gsub("/+$", "")
    root = (ffiUtil.realpath(root) or root):gsub("/+$", "")
    local lpath_prefix = root:sub(#base + 2)

    local ui = require("apps/filemanager/filemanager").instance or require("apps/reader/readerui").instance
    local bookinfo = ui and ui.bookinfo
    local added, from_props = 0, 0
    local function walk(dir, lpath_dir)
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, dir_obj do
            if not util.stringStartsWith(name, ".") then
                local path = dir .. "/" .. name
                local lpath = lpath_dir == "" and name or lpath_dir .. "/" .. name
                local attr = lfs.symlinkattributes(path)
                local is_link = attr and attr.mode == "link"
                if is_link then
                    attr = lfs.attributes(path) -- follow file links, skip dangling ones
                end
                if attr and attr.mode == "directory" then
                    -- directory symlinks are not followed, to avoid loops
                    if not is_link and path ~= data_dir and FileChooser:show_dir(name) then
                        walk(path, lpath)
                    end
                elseif attr and attr.mode == "file" and not known[lpath] then
                    local title, ext = util.splitFileNameSuffix(name)
                    if exts[ext:lower()] then
                        local book = {
                            _stub_ = true,
                            uuid = random.uuid(true):lower(),
                            lpath = lpath,
                            last_modified = os.date("!%FT%T.000000+00:00", attr.modification),
                            size = attr.size,
                            title = title,
                            authors = rapidjson.array({"Unknown"}),
                            author_sort = "Unknown",
                            tags = rapidjson.array({}),
                        }
                        -- metadata KOReader already has (sidecar, CoverBrowser cache, custom metadata),
                        -- without opening the document: enough for calibre to match the book
                        local props = bookinfo and bookinfo:getDocProps(path, nil, true)
                        if props and props.title and props.title ~= "" then
                            book._stub_ = nil
                            book.title = props.title
                            -- one author per line, and "&" separates authors like calibre does
                            local authors = props.authors and util.splitToArray(props.authors, "%s*[\n&]%s*")
                            if authors and #authors > 0 then
                                book.authors = rapidjson.array(authors)
                                book.author_sort = nil
                            end
                            from_props = from_props + 1
                        end
                        table.insert(self.books, slim(book))
                        known[lpath] = true
                        added = added + 1
                    end
                end
            end
        end
    end
    walk(root, lpath_prefix)

    logger.info(string.format("calibre scan of %s added %d books (%d with known metadata) in %.3f milliseconds",
        root, added, from_props, time.to_ms(time.since(start_time))))
    return added
end

-- removes unused metadata from books
function CalibreMetadata:cleanUnused(is_search)
    for index, book in ipairs(self.books) do
        self.books[index] = slim(book, is_search)
    end

    -- We don't want to stomp on the library's actual JSON db for metadata searches.
    if is_search then
        return
    end

    self:saveBookList()
end

-- cleans all temp data stored for current library.
function CalibreMetadata:clean()
    self.books = rapidjson.array({})
    self.drive = rapidjson.array({})
    self.path = nil
    self.driveinfo = nil
    self.metadata = nil
end

-- get keys from driveinfo.calibre
function CalibreMetadata:getDeviceInfo(dir, kind)
    if not dir or not kind then return end
    local _, ok_drive, __, driveinfo = findCalibreFiles(dir)
    if not ok_drive then return end
    local drive = self:loadDeviceInfo(driveinfo)
    if drive then
        return drive[kind]
    end
end

-- initialize a directory as a calibre library.

-- This is the main function. Call it to initialize a calibre library
-- in a given path. It will find calibre files if they're on disk and
-- try to load info from them.

-- NOTE: Take special notice of the books table, because it could be huge.
-- If you're not working with the metadata directly (ie: in wireless connections)
-- you should copy relevant data to another table and free this one to keep things tidy.

function CalibreMetadata:init(dir, is_search)
    if not dir then return end
    local start_time = time.now()
    self.path = dir
    local ok_meta, ok_drive, file_meta, file_drive = findCalibreFiles(dir)
    self.driveinfo = file_drive
    if ok_drive then
        self.drive = self:loadDeviceInfo()
    end
    self.metadata = file_meta
    if ok_meta then
        self.books = self:loadBookList()
    elseif is_search then
        -- no metadata to search
        return false
    end

    local msg
    if is_search then
        self:cleanUnused(is_search)
        msg = string.format("(search) in %.3f milliseconds: %d books",
            time.to_ms(time.since(start_time)), #self.books)
    else
        self:loadStubs()
        local deleted_count = self:prune()
        self:scan()
        self:cleanUnused()
        msg = string.format("in %.3f milliseconds: %d books. %d pruned",
            time.to_ms(time.since(start_time)), #self.books, deleted_count)
    end
    logger.info(string.format("calibre info loaded from disk %s", msg))
    return true
end

return CalibreMetadata
