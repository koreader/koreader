--[[--
The DRM-free gate.

khome can only open books without copy protection, so the Store shows and sells only
those. Everything a provider returns passes through here before the facade hands it to
the UI. A title is kept only when it is a valid book record AND every one of its
formats says `drm = "none"`; "unknown" is treated as protected, and a record that
doesn't follow the schema is dropped too (if we can't read it, we can't vouch for it).

This module only ever decides what to show. It never removes, bypasses or decrypts
copy protection, and nothing here may ever be changed to do so.
--]]

local Archiver = require("ffi/archiver")
local Provider = require("khomestore_provider")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local Filter = {}

--- True when `book` may be shown: a valid record that is provably DRM-free.
function Filter.allowed(book)
    return Provider.validate(book) == true and Provider.isDrmFree(book)
end

--- `book` itself when it may be shown, otherwise nil.
function Filter.book(book)
    if Filter.allowed(book) then return book end
    return nil
end

--- Keeps the books that may be shown, in order.
-- @treturn table the kept books (a new list)
-- @treturn int how many were left out
function Filter.books(list)
    local kept, dropped = {}, 0
    if type(list) ~= "table" then return kept, dropped end
    for __, book in ipairs(list) do
        if Filter.allowed(book) then
            table.insert(kept, book)
        else
            dropped = dropped + 1
        end
    end
    return kept, dropped
end

--- Filters a provider's front page: { featured = {…}, new = {…}, bestsellers = {…} }.
-- @treturn table the same shape, every list filtered (missing sections become empty)
function Filter.home(sections)
    local out = {}
    if type(sections) ~= "table" then return out end
    for name, list in pairs(sections) do
        if type(name) == "string" and type(list) == "table" then
            out[name] = Filter.books(list)
        end
    end
    return out
end

--- Filters one page of browse/search results: { items = {…}, page = n, has_more = bool }.
-- Counts from the provider (totals) are not passed on: they include hidden titles.
function Filter.page(result)
    if type(result) ~= "table" then
        return { items = {}, page = 1, has_more = false }
    end
    return {
        items = Filter.books(result.items),
        page = tonumber(result.page) or 1,
        has_more = result.has_more == true,
    }
end

--- The line shown when some purchases are hidden, or nil when none are.
function Filter.hiddenNote(count)
    if not count or count < 1 then return nil end
    return T(N_("1 purchase uses copy protection and can't be read here.",
                "%1 purchases use copy protection and can't be read here.", count), count)
end

--- Filters the reader's purchases.
-- @treturn table { items = {downloadable books}, hidden_count = n, note = "one line" or nil }
function Filter.library(list)
    local items, hidden = Filter.books(list)
    return {
        items = items,
        hidden_count = hidden,
        note = Filter.hiddenNote(hidden),
    }
end

-- Files inside an EPUB that mean "this copy is locked": a Readium LCP licence or an
-- Adobe rights file. (META-INF/encryption.xml alone is not a sign: DRM-free books use
-- it for embedded fonts.)
local PROTECTION_MARKERS = {
    ["META-INF/license.lcpl"] = true,
    ["META-INF/rights.xml"] = true,
}

--- A last check on a downloaded file: does it carry copy protection after all?
-- Looks only, never touches: a protected file is reported so the caller can delete it.
-- @treturn bool true when the file is an Adobe download ticket or a locked EPUB
function Filter.fileLooksProtected(path)
    local f = io.open(path, "rb")
    if not f then return false end
    local head = f:read(512) or ""
    f:close()
    -- An .acsm ticket instead of a book.
    if head:find("<fulfillmentToken", 1, true) then return true end
    -- An LCP licence file instead of a book.
    if head:match("^%s*{") and head:find('"encryption"', 1, true) and head:find('"provider"', 1, true) then
        return true
    end
    if head:sub(1, 2) ~= "PK" then return false end
    local arc = Archiver.Reader:new()
    local ok, found = pcall(function()
        if not arc:open(path) then return false end
        for entry in arc:iterate() do
            if PROTECTION_MARKERS[entry.path] then return true end
        end
        return false
    end)
    pcall(arc.close, arc)
    if not ok then
        logger.warn("khomestore: could not inspect a downloaded file")
        return false
    end
    return found
end

return Filter
