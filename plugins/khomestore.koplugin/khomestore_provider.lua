--[[--
The store provider interface, and the one place where a "book" is defined.

A provider is one source of books (the mock store, the curated picks, one day a real
shop). The UI never talks to a provider: it talks to the facade in `khomestore_store`,
which runs everything a provider says through the DRM-free gate in `khomestore_filter`.

## Rules for every provider

- **DRM-free only.** A provider reports the copy protection of every format honestly
  (`drm = "none" | "lcp" | "adobe" | "unknown"`); the facade drops everything that is
  not provably `"none"`. A provider never strips, bypasses or decrypts DRM.
- **Approved channels only.** A provider talks to a shop only through an API or feed
  the shop has approved. No scraping.
- **No card details.** Buying happens on the reader's phone: `purchaseHandoff` returns
  a link that the UI shows as a QR code.
- **Never block.** Every method that may take time is asynchronous and reports through
  `callback(result, err)`. Exactly one of `result` / `err` is set. `err` is one plain
  sentence a reader can act on ("You're offline. Connect to Wi-Fi and try again.").
  A callback may run before the method returns (cached or instant answers), so callers
  must not rely on either order.

## Book record

    {
        id         = "mock-007",             -- string, unique within the provider (required)
        title      = "The Salt Road",        -- string (required)
        authors    = { "Ilse Varga" },       -- list of strings, may be empty (required)
        formats    = {                       -- list (required; empty means "can't be read here")
            { format = "EPUB", drm = "none" },   -- format: "EPUB" | "PDF"
            { format = "PDF",  drm = "none" },   -- drm: "none" | "lcp" | "adobe" | "unknown"
        },                                   -- a format may also carry `size` (bytes) and
                                             -- `sha256` (lowercase hex of the file)
        cover      = nil,                    -- optional: https URL or local file path
        blurb      = "A short description.", -- optional string
        price      = { amount = 499, currency = "USD" }, -- optional: integer minor units + ISO 4217
        language   = "en",                   -- optional string
        publisher  = "Larkfield Press",      -- optional string
        published  = 2021,                   -- optional integer year
        categories = { "fiction" },          -- optional list of category ids
        isbn       = "9780000000002",        -- optional string
        url        = "https://example.com/book/7", -- optional http(s) link to the book's page
        purchased  = "2026-03-14",           -- optional, library items only: day of purchase
    }

A "book summary" (what lists carry) is the same record with only the required fields
guaranteed; ask `book(id)` for the full one.

Use `Provider.validate(book)` to check a record, `Provider.isDrmFree(book)` to learn
whether it may be shown, `Provider.readableFormats(book)` for the formats that can be
read on this device, and `Provider.formatPrice(price)` to display a price.
--]]

local T = require("ffi/util").template
local _ = require("gettext")

local Provider = {
    --- Short machine name, e.g. "mock". Set by each provider.
    id = "base",
    --- Name a reader may see, e.g. _("Demo store").
    name = "",
}
Provider.__index = Provider

--- Formats khome can open.
Provider.FORMATS = { EPUB = true, PDF = true }
--- Known copy-protection values. Only "none" can be read here.
Provider.DRM = { none = true, lcp = true, adobe = true, unknown = true }
--- File extension for each format.
Provider.EXTENSIONS = { EPUB = "epub", PDF = "pdf" }

--- The message used when a provider can't do what was asked.
Provider.NOT_SUPPORTED = _("This store can't do that yet.")

--- Makes a provider class (or a subclass of one).
function Provider:extend(o)
    o = o or {}
    o.__index = o
    return setmetatable(o, self)
end

--- Makes a provider instance. `o` holds its options.
function Provider:new(o)
    o = setmetatable(o or {}, self)
    if o.init then o:init() end
    return o
end

-- ---------------------------------------------------------------------------
-- The interface. Providers override what they support; the rest answers
-- "not available" so the UI never has to check for missing methods.
-- ---------------------------------------------------------------------------

--- What this provider can do. The UI hides what is false.
-- @treturn table { search, browse, library, download, purchase_handoff, sign_in } booleans
function Provider:capabilities()
    return {
        search = false,
        browse = false,
        library = false,
        download = false,
        purchase_handoff = false,
        sign_in = false,
    }
end

--- The store's front page.
-- callback({ featured = {book summary, …}, new = {…}, bestsellers = {…} }, err)
-- A section may be missing or empty.
function Provider:home(callback)
    callback(nil, self.NOT_SUPPORTED)
end

--- The list of categories.
-- callback({ { id = "fiction", title = "Fiction" }, … }, err)
function Provider:categories(callback)
    callback(nil, self.NOT_SUPPORTED)
end

--- One page of a category. Pages start at 1.
-- callback({ items = {book summary, …}, page = 1, has_more = true }, err)
function Provider:browse(category_id, page, callback)
    callback(nil, self.NOT_SUPPORTED)
end

--- One page of search results. Pages start at 1. Same result shape as `browse`.
function Provider:search(query, page, callback)
    callback(nil, self.NOT_SUPPORTED)
end

--- The full record of one book.
-- callback(book, err)
function Provider:book(id, callback)
    callback(nil, self.NOT_SUPPORTED)
end

--- Where the reader buys `book` on their phone.
-- callback({ url = "https://…", note = "one line shown under the QR code" }, err)
-- The URL must be https and may carry an affiliate code.
function Provider:purchaseHandoff(book, callback)
    callback(nil, self.NOT_SUPPORTED)
end

--- Signs in. `credentials` is { email = "…", password = "…" }.
-- callback({ account = "name shown to the reader", token = "session token" }, err)
-- The facade stores the token (mode 600); the password must not be kept anywhere.
function Provider:signIn(credentials, callback)
    callback(nil, self.NOT_SUPPORTED)
end

--- Takes back a session saved by an earlier `signIn` ({ account = …, token = … }).
-- Synchronous and offline: returns true when the provider accepts it. An expired
-- token is found out later, when a call answers with an error.
function Provider:restoreSession(session) -- luacheck: ignore 212
    return false
end

--- Forgets the session. Synchronous.
function Provider:signOut()
end

--- The reader's purchases, DRM ones included (the facade hides those and counts them).
-- callback({ book record, … }, err)
function Provider:library(callback)
    callback(nil, self.NOT_SUPPORTED)
end

--- Fetches one purchased book.
-- `item` is { book = <book record>, format = "EPUB" | "PDF", filename = "….part" },
-- made by the facade. The provider writes exactly `dest_dir .. "/" .. item.filename`
-- and nothing else: the facade checks the file and gives it its final name.
-- `progress_cb(fraction, bytes_done, bytes_total)` may be called any number of times
-- (fraction is 0..1; the byte counts may be nil).
-- callback({ path = "<the file written>", sha256 = "<hex, when the shop publishes one>" }, err)
function Provider:download(item, dest_dir, progress_cb, callback)
    callback(nil, self.NOT_SUPPORTED)
end

-- ---------------------------------------------------------------------------
-- Book record helpers (plain functions: call them with a dot).
-- ---------------------------------------------------------------------------

local function isString(v, allow_empty)
    return type(v) == "string" and (allow_empty or v ~= "")
end

local function isInteger(v)
    return type(v) == "number" and v == math.floor(v) and v == v and v ~= math.huge and v ~= -math.huge
end

local function isStringList(v)
    if type(v) ~= "table" then return false end
    local n = 0
    for k, s in pairs(v) do
        if type(k) ~= "number" or not isString(s) then return false end
        n = n + 1
    end
    return n == #v
end

local OPTIONAL_STRINGS = { "cover", "blurb", "language", "publisher", "isbn", "purchased" }

--- Checks a book record against the schema above.
-- @treturn bool true when valid
-- @treturn string for developers (never shown to readers): what is wrong
function Provider.validate(book)
    if type(book) ~= "table" then return false, "book is not a table" end
    if not isString(book.id) then return false, "id must be a non-empty string" end
    if not isString(book.title) then return false, "title must be a non-empty string" end
    if not isStringList(book.authors) then return false, "authors must be a list of strings" end
    if type(book.formats) ~= "table" then return false, "formats must be a list" end
    local count = 0
    for k, f in pairs(book.formats) do
        count = count + 1
        if type(k) ~= "number" or type(f) ~= "table" then return false, "formats must be a list of tables" end
        if not Provider.FORMATS[f.format] then return false, "unknown format" end
        if not Provider.DRM[f.drm] then return false, "unknown drm value" end
        if f.sha256 ~= nil and not (isString(f.sha256) and f.sha256:match("^%x+$") and #f.sha256 == 64) then
            return false, "sha256 must be 64 hex digits"
        end
        if f.size ~= nil and not (isInteger(f.size) and f.size >= 0) then
            return false, "size must be a whole number of bytes"
        end
    end
    if count ~= #book.formats then return false, "formats must be a list" end
    for __, key in ipairs(OPTIONAL_STRINGS) do
        if book[key] ~= nil and not isString(book[key], true) then
            return false, key .. " must be a string"
        end
    end
    if book.price ~= nil then
        local p = book.price
        if type(p) ~= "table" or not isInteger(p.amount) or p.amount < 0 then
            return false, "price.amount must be a whole number of minor units"
        end
        if not (isString(p.currency) and p.currency:match("^%u%u%u$")) then
            return false, "price.currency must be a 3-letter ISO code"
        end
    end
    if book.published ~= nil and not (isInteger(book.published) and book.published > 0 and book.published < 10000) then
        return false, "published must be a year"
    end
    if book.categories ~= nil and not isStringList(book.categories) then
        return false, "categories must be a list of strings"
    end
    if book.url ~= nil and not (isString(book.url) and book.url:match("^https?://[^%s]+$")) then
        return false, "url must be an http(s) link"
    end
    return true
end

--- True only when the book has at least one format and EVERY format the store would
-- deliver is free of copy protection. "unknown" counts as protected.
function Provider.isDrmFree(book)
    if type(book) ~= "table" or type(book.formats) ~= "table" or #book.formats == 0 then
        return false
    end
    for __, f in ipairs(book.formats) do
        if type(f) ~= "table" or f.drm ~= "none" or not Provider.FORMATS[f.format] then
            return false
        end
    end
    return true
end

--- The formats of `book` that can be opened here, best first (EPUB before PDF).
-- Empty unless the whole book is DRM-free.
-- @treturn table list of format names, e.g. { "EPUB", "PDF" }
function Provider.readableFormats(book)
    local list = {}
    if not Provider.isDrmFree(book) then return list end
    local seen = {}
    for __, f in ipairs(book.formats) do
        seen[f.format] = true
    end
    if seen.EPUB then table.insert(list, "EPUB") end
    if seen.PDF then table.insert(list, "PDF") end
    return list
end

--- The entry of `book.formats` for a format name, or nil.
function Provider.formatEntry(book, format)
    if type(book) ~= "table" or type(book.formats) ~= "table" then return nil end
    for __, f in ipairs(book.formats) do
        if type(f) == "table" and f.format == format then return f end
    end
end

-- Currencies without minor units, and the signs readers expect.
local ZERO_DECIMAL = { JPY = true, KRW = true, VND = true, CLP = true, ISK = true }
local SYMBOLS = {
    USD = "$", EUR = "€", GBP = "£", JPY = "¥", AUD = "A$", CAD = "C$", NZD = "NZ$", INR = "₹",
}

--- A price as a reader expects to see it: "$4.99", "€12.00", "¥500", "12.50 CHF",
-- "Free" for zero, and "" when there is no (valid) price.
function Provider.formatPrice(price)
    if type(price) ~= "table" or not isInteger(price.amount) or price.amount < 0
            or type(price.currency) ~= "string" then
        return ""
    end
    if price.amount == 0 then return _("Free") end
    local number
    if ZERO_DECIMAL[price.currency] then
        number = string.format("%d", price.amount)
    else
        number = string.format("%d.%02d", math.floor(price.amount / 100), price.amount % 100)
    end
    local symbol = SYMBOLS[price.currency]
    if symbol then return symbol .. number end
    -- @translators %1 is an amount, %2 is a currency code: "12.50 CHF".
    return T(_("%1 %2"), number, price.currency)
end

--- The authors as one line: "A", "A and B", "A, B and C". "" when unknown.
function Provider.formatAuthors(book)
    local a = type(book) == "table" and book.authors or nil
    if type(a) ~= "table" or #a == 0 then return "" end
    if #a == 1 then return a[1] end
    -- @translators %1 and %2 are author names (or a comma-separated list of names).
    return T(_("%1 and %2"), table.concat(a, ", ", 1, #a - 1), a[#a])
end

return Provider
