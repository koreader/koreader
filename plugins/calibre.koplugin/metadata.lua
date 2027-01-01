--[[--
This module implements functions for loading, saving and editing calibre metadata files.

Calibre uses JSON to store metadata on device after each wired transfer.
In wireless transfers calibre sends the same metadata to the client, which is in charge
of storing it.

@module koplugin.calibre.metadata
--]]--

local CalibreExtensions = require("extensions")
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local rapidjson = require("rapidjson")
local logger = require("logger")
local random = require("random")
local util = require("util")
local time = require("ui/time")

local used_metadata = {
    "uuid",
    "lpath",
    "last_modified",
    "size",
    "title",
    "title_sort",
    "authors",
    "author_sort",
    "tags",
    "series",
    "series_index",
    "pubdate",
    "publisher",
    "rating",
    "user_metadata",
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

-- what calibre needs to use a custom column it reads back: it breaks on some of them without these
local used_column_metadata = {
    "datatype",
    "name",
    "is_custom",
    "is_multiple",
    "is_multiple2",
    "display",
    "#value#",
    "#extra#",
}

-- Calibre describes every custom column in every book, set or not. That's most of a big metadata
-- file, so only keep the columns that are set for this book.
local function slimColumns(columns)
    local function isSet(value)
        -- false is a value: a Yes/No column set to No
        return value ~= nil and value ~= rapidjson.null and not (type(value) == "table" and #value == 0)
    end
    local slim_columns = rapidjson.object({})
    for name, column in pairs(type(columns) == "table" and columns or {}) do
        if type(column) == "table" and isSet(column["#value#"]) then
            slim_columns[name] = rapidjson.object({})
            for _, k in ipairs(used_column_metadata) do
                slim_columns[name][k] = column[k]
            end
        end
    end
    return slim_columns
end

local function slim(book, is_search)
    local slim_book = rapidjson.object({})
    for _, k in ipairs(is_search and search_used_metadata or used_metadata) do
        if k == "tags" or k == "authors" then
            -- an empty list may have been saved as an object
            local list = book[k]
            slim_book[k] = type(list) == "table" and #list > 0 and list or rapidjson.array({})
        elseif k == "user_metadata" then
            slim_book[k] = slimColumns(book[k]) -- never null: calibre skips the whole book if it is
        else
            slim_book[k] = book[k] or rapidjson.null
        end
    end
    return slim_book
end

--- find calibre files for a given dir
local function findCalibreFiles(dir)
    local function existOrLast(file)
        local fullname
        local options = { file, "." .. file }
        for _, option in ipairs(options) do
            fullname = dir .. "/" .. option
            if util.fileExists(fullname) then
                return true, fullname
            end
        end
        return false, dir .. "/" .. file
    end
    local ok_meta, file_meta = existOrLast("metadata.calibre")
    local ok_drive, file_drive = existOrLast("driveinfo.calibre")
    return ok_meta, ok_drive, file_meta, file_drive
end

-- Loads and slims the books one by one: the whole file can take too much memory at once.
-- Calibre and rapidjson.dump both indent it, so a book ends at the "}" aligned with its "{"
-- (line breaks in strings are escaped). Returns nil if the file isn't laid out like that.
local function loadBooks(path)
    local file = io.open(path, "r")
    if not file then return end
    local books = rapidjson.array({})
    local nextLine = file:lines()
    local complete = false
    local is_list = nextLine() == "["
    local line = nextLine()
    local book_start = is_list and line and line:match("^ +{$")
    if book_start then
        local book_end = book_start:gsub("{", "}")
        local book_end_comma = book_end .. ","
        while line == book_start do
            local lines = {}
            repeat
                table.insert(lines, line)
                line = nextLine()
            until not line or line == book_end or line == book_end_comma
            table.insert(lines, "}")
            local book = line and rapidjson.decode(table.concat(lines, "\n"))
            if not book then break end
            table.insert(books, slim(book))
            complete = line == book_end
            line = nextLine()
        end
        complete = complete and line == "]"
    end
    file:close()
    return complete and books or nil
end

-- Keeps new_books across connects, so a connect interrupted before calibre read all the books
-- resumes. Not a field of the entries: slim() only keeps the known keys.
local NEW_BOOKS_FILE = ".new_books.koreader"

local CalibreMetadata = {
    -- info about the library itself. It should
    -- hold a table with the contents of "driveinfo.calibre"
    drive = rapidjson.array({}),
    -- info about the books in this library. It should
    -- hold a table with the contents of "metadata.calibre"
    books = rapidjson.array({}),
    -- lpaths of the books listed by addNewBooks() that KOReader has no title for: calibre has to
    -- read their metadata from the file. A book leaves it when calibre sends its real metadata.
    -- Saved in NEW_BOOKS_FILE by saveBookList(), loaded by init().
    new_books = {},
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
function CalibreMetadata:loadBookList(is_search)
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
    local books = not is_search and loadBooks(self.metadata)
    if books then
        return books
    end
    -- Fast and light on memory, but it only keeps the fields a search needs (not author_sort,
    -- title_sort, custom columns...), and what it drops is lost when we write the file back.
    local err
    books, err = rapidjson.load_calibre(self.metadata)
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
    -- only the books still listed, and no file when calibre has read them all
    local new_books = {}
    for _, book in ipairs(books) do
        if self.new_books[book.lpath] then
            table.insert(new_books, book.lpath)
        end
    end
    file = self.path .. "/" .. NEW_BOOKS_FILE
    if #new_books > 0 then
        rapidjson.dump(new_books, file)
    else
        os.remove(file)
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
        self.new_books[book.lpath] = nil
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
    util.arrayRemove(self.books, function(t, index)
        local path = self.path .. "/" .. t[index].lpath
        if not util.fileExists(path) then
            logger.dbg("prunning book from DB at index", index, "path", path)
            count = count + 1
            return false
        end
        return true
    end)
    if count > 0 then
        self:saveBookList()
    end
    return count
end

local comic_exts = { cb7 = true, cbr = true, cbt = true, cbz = true }

function CalibreMetadata:addNewBooks()
    local known = {}
    for _, book in ipairs(self.books) do
        known[book.lpath] = true
    end
    local extensions = {}
    for _, ext in ipairs(CalibreExtensions:get()) do
        extensions[ext] = true
    end
    local data_dir = DataStorage:getDataDir() .. "/"
    local ui = require("apps/filemanager/filemanager").instance or require("apps/reader/readerui").instance
    util.findFiles(self.path, function(path, name, attr)
        local lpath = path:sub(#self.path + 2)
        local ext = util.getFileNameSuffix(name)
        if extensions[ext:lower()] and not known[lpath] and not ("/" .. lpath):find("/%.")
                and path:find(data_dir, 1, true) ~= 1 then
            local props = ui.bookinfo:getDocProps(path, nil, true)
            -- display_title falls back to the file name, title is nil when KOReader has none.
            -- If KOReader has read the file (it knows the page count) and found no title, calibre
            -- won't find one either and would name the book after its temporary file: keep the file
            -- name. Not for comics: calibre reads their ComicInfo.xml, KOReader doesn't.
            if not props.title and (not props.pages or comic_exts[ext:lower()]) then
                self.new_books[lpath] = true
            end
            table.insert(self.books, {
                uuid = random.uuid(true):lower(),
                lpath = lpath,
                last_modified = os.date("!%FT%T.000000+00:00", attr.modification),
                size = attr.size,
                title = props.display_title,
                authors = props.authors and props.authors ~= "" and util.splitToArray(props.authors, "%s*[\n&]%s*")
                    or { "Unknown" },
                tags = rapidjson.array({}),
            })
        end
    end)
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
        self.books = self:loadBookList(is_search)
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
        self.new_books = {}
        local new_books_file = self.path .. "/" .. NEW_BOOKS_FILE
        for _, lpath in ipairs(util.fileExists(new_books_file) and rapidjson.load(new_books_file) or {}) do
            self.new_books[lpath] = true
        end
        local deleted_count = self:prune()
        self:addNewBooks()
        self:cleanUnused()
        msg = string.format("in %.3f milliseconds: %d books. %d pruned",
            time.to_ms(time.since(start_time)), #self.books, deleted_count)
    end
    logger.info(string.format("calibre info loaded from disk %s", msg))
    return true
end

return CalibreMetadata
