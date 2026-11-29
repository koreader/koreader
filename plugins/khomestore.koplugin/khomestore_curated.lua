--[[--
Curated picks: the Store's provider from day one, until a shop is connected.

A short, hand-checked list of DRM-free books (see `khomestore_curated_data` for the
list and the rules for adding to it). It works without a network connection: the list
ships with khome. Buying is a link to the book's page at the shop, shown as a QR code;
there is no sign-in, no purchases list and no download here, so readers bring bought
books over with Wi-Fi transfer or USB.

An entry that doesn't follow the rules (a missing field, a link that isn't https, any
format that isn't `drm = "none"`, no `checked` date) is left out.

Settings: `khome_store_affiliate_tag`, a string like "name=value" given to us by the
shop's affiliate programme. When set, it is added to every buy link.
--]]

local PICKS = require("khomestore_curated_data")
local Provider = require("khomestore_provider")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local CATEGORY_TITLES = {
    fiction = _("Fiction"),
    mystery = _("Mystery & crime"),
    scifi = _("Science fiction & fantasy"),
    romance = _("Romance"),
    history = _("History"),
    science = _("Science & nature"),
    cooking = _("Food & drink"),
    classics = _("Classics"),
    children = _("Children's books"),
    biography = _("Biography"),
    nonfiction = _("Non-fiction"),
}

local Curated = Provider:extend{
    id = "curated",
    name = _("Our picks"),
    --- The list of entries. nil means the list shipped in `khomestore_curated_data`.
    data = nil,
    --- "name=value" added to buy links. nil means the `khome_store_affiliate_tag` setting.
    affiliate_tag = nil,
    page_size = 10,
}

-- Turns one data entry into a book record, or nil when it breaks a rule.
local function toBook(entry)
    if type(entry) ~= "table" then return nil, "not a table" end
    if type(entry.buy_url) ~= "string" or not entry.buy_url:match("^https://[^%s]+$") then
        return nil, "buy_url must be an https link"
    end
    if type(entry.checked) ~= "string" or not entry.checked:match("^%d%d%d%d%-%d%d%-%d%d$") then
        return nil, "checked must be the date the entry was last checked"
    end
    if type(entry.blurb) ~= "string" or entry.blurb == "" then
        return nil, "blurb is missing"
    end
    local authors = entry.authors
    if authors == nil and type(entry.author) == "string" and entry.author ~= "" then
        authors = { entry.author }
    end
    local book = {
        id = entry.id,
        title = entry.title,
        authors = authors,
        blurb = entry.blurb,
        formats = entry.formats,
        price = entry.price,
        categories = entry.categories,
        language = entry.language,
        publisher = entry.publisher,
        published = entry.published,
        isbn = entry.isbn,
        cover = entry.cover,
        url = entry.buy_url,
    }
    local ok, why = Provider.validate(book)
    if not ok then return nil, why end
    if #book.authors == 0 then return nil, "author is missing" end
    if not Provider.isDrmFree(book) then return nil, "not DRM-free" end
    return book
end

function Curated:init()
    local data = self.data or PICKS
    self.books, self.by_id = {}, {}
    for i, entry in ipairs(type(data) == "table" and data or {}) do
        local book, why = toBook(entry)
        if book and not self.by_id[book.id] then
            table.insert(self.books, book)
            self.by_id[book.id] = book
        else
            logger.warn("khomestore: curated entry", i, "left out:", why or "duplicate id")
        end
    end
end

function Curated:capabilities()
    local has_books = #self.books > 0
    return {
        search = has_books,
        browse = has_books,
        library = false,
        download = false,
        purchase_handoff = has_books,
        sign_in = false,
    }
end

function Curated:_page(list, page)
    page = math.max(1, math.floor(tonumber(page) or 1))
    local first = (page - 1) * self.page_size + 1
    local items = {}
    for i = first, math.min(#list, first + self.page_size - 1) do
        table.insert(items, list[i])
    end
    return { items = items, page = page, has_more = first + self.page_size - 1 < #list }
end

function Curated:home(callback)
    local featured = {}
    for __, book in ipairs(self.books) do
        table.insert(featured, book)
    end
    callback({ featured = featured, new = {}, bestsellers = {} })
end

function Curated:categories(callback)
    local list, seen = {}, {}
    for __, book in ipairs(self.books) do
        local ids = book.categories or {}
        for i = 1, #ids do
            local id = ids[i]
            if not seen[id] then
                seen[id] = true
                table.insert(list, { id = id, title = CATEGORY_TITLES[id] or (id:sub(1, 1):upper() .. id:sub(2)) })
            end
        end
    end
    callback(list)
end

function Curated:browse(category_id, page, callback)
    local list = {}
    for __, book in ipairs(self.books) do
        local ids = book.categories or {}
        for i = 1, #ids do
            if ids[i] == category_id then
                table.insert(list, book)
                break
            end
        end
    end
    callback(self:_page(list, page))
end

function Curated:search(query, page, callback)
    local needle = util.trim(tostring(query or "")):lower()
    local list = {}
    if needle ~= "" then
        for __, book in ipairs(self.books) do
            local hay = (book.title .. "\n" .. table.concat(book.authors, "\n")):lower()
            if hay:find(needle, 1, true) then table.insert(list, book) end
        end
    end
    callback(self:_page(list, page))
end

function Curated:book(id, callback)
    local book = self.by_id[id]
    if not book then
        return callback(nil, _("That book couldn't be found."))
    end
    callback(book)
end

-- Adds "name=value" to a link's query, before any #fragment.
local function withTag(url, tag)
    if type(tag) ~= "string" or not tag:match("^[%w_%-%.]+=[%w_%-%.~%%]+$") then
        return url
    end
    local base, fragment = url:match("^([^#]*)(#?.*)$")
    return base .. (base:find("?", 1, true) and "&" or "?") .. tag .. fragment
end

function Curated:purchaseHandoff(book, callback)
    local known = type(book) == "table" and self.by_id[book.id]
    if not known then
        return callback(nil, _("That book couldn't be found."))
    end
    local tag = self.affiliate_tag
    if tag == nil then
        tag = G_reader_settings:readSetting("khome_store_affiliate_tag")
    end
    callback({
        url = withTag(known.url, tag),
        note = _("Scan this with your phone to buy the book from the shop's website."),
    })
end

return Curated
