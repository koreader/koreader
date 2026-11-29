--[[--
A pretend book shop, for building the Store screens and for tests.

Nothing here touches the network. The catalog is about forty books: invented titles by
invented authors from invented publishers, plus a few public-domain classics. Some are
marked with copy protection (`lcp`, `adobe`, `unknown`, and one "mixed") on purpose, so
that the DRM-free gate always has something to hide. Any likeness to a real book or
person is a coincidence.

    local Mock = require("khomestore_mock")
    local mock = Mock:new{ latency = 0 }      -- 0: callbacks run at once (tests)
    mock.fail_next = "offline"                -- the next call fails with that error
    mock.corrupt_next_download = true         -- the next download arrives damaged

Sign in with reader@example.com and any password. Buy links point to
https://example.com/khome-mock-store/book/<id>.

Options: `latency` (seconds before each answer, default 0.4), `page_size` (default 10),
`fail_next` ("offline" | "server" | "session"), `corrupt_next_download`.
--]]

local Archiver = require("ffi/archiver")
local Provider = require("khomestore_provider")
local UIManager = require("ui/uimanager")
local sha2 = require("ffi/sha2")
local util = require("util")
local _ = require("gettext")

local BASE_URL = "https://example.com/khome-mock-store/book/"
local ACCOUNT = "reader@example.com"
local TOKEN_PREFIX = "mock-session-"

local CATEGORIES = {
    { id = "fiction", title = _("Fiction") },
    { id = "mystery", title = _("Mystery & crime") },
    { id = "scifi", title = _("Science fiction & fantasy") },
    { id = "romance", title = _("Romance") },
    { id = "history", title = _("History") },
    { id = "science", title = _("Science & nature") },
    { id = "cooking", title = _("Food & drink") },
    { id = "classics", title = _("Classics") },
}

-- Format shorthands for the table below.
local E, P = "EPUB", "PDF"
local function fmt(...)
    local list, args = {}, { ... }
    for i = 1, #args, 2 do
        table.insert(list, { format = args[i], drm = args[i + 1] })
    end
    return list
end

-- { number, title, author, category, year, price in cents, formats, publisher, blurb }
-- The blurbs are not translated: they stand in for text a shop would send.
local ROWS = {
    { 1, "The Lamplighter of Quillhaven", "Ilse Vargathorn", "fiction", 2024, 699, fmt(E, "none"), "Larkfield Press",
      "When the last gas lamp in Quillhaven goes dark, its keeper sets out to learn who has been buying up the night." },
    { 2, "A Winter of Borrowed Umbrellas", "Tobiah Quenell", "fiction", 2023, 549, fmt(E, "none", P, "none"), "Tidewater & Finch",
      "Three strangers share one flat, one umbrella and a secret none of them meant to keep." },
    { 3, "What the Ferryman Owed", "Marguerite Oyelaran-Pask", "fiction", 2022, 799, fmt(E, "lcp"), "Halloway Street Editions",
      "A river town, a debt forty years old, and the granddaughter who comes to collect it." },
    { 4, "Seven Rooms Above the Bakery", "Dessa Hollowmere", "fiction", 2025, 899, fmt(E, "none"), "Larkfield Press",
      "Seven tenants, seven doors and the smell of bread at four in the morning: a novel told one room at a time." },
    { 5, "The Cartographer's Second Daughter", "Anselm Brightwater-Ko", "fiction", 2021, 649, fmt(E, "adobe"), "Brackenmoor House",
      "She was never meant to inherit the maps. She was certainly never meant to correct them." },

    { 6, "Murder at Thistledown Halt", "Peregrine Ashcombe-Lyle", "mystery", 2024, 599, fmt(E, "none"), "Ninth Lantern Books",
      "The 6:15 arrives on time, one passenger short. A country-station mystery with a stationmaster who notices everything." },
    { 7, "The Clockmaker Vanishes Twice", "Odalys Fennimore-Rook", "mystery", 2023, 499, fmt(E, "none"), "Ninth Lantern Books",
      "A locked workshop, forty ticking clocks and a man who has now disappeared from it on two separate occasions." },
    { 8, "Inspector Pell and the Glass Orchard", "Corwin Maddox-Tey", "mystery", 2022, 699, fmt(E, "unknown"), "Copperleaf Publishing",
      "Someone is breaking the glass pears of Lord Averin's orchard, one a night. Inspector Pell suspects it is not about fruit." },
    { 9, "A Quiet Poison in Marrow Lane", "Henrietta Voss-Akande", "mystery", 2025, 749, fmt(E, "none", P, "none"), "Tidewater & Finch",
      "The neighbours of Marrow Lane agree on only one thing: nobody liked the victim's marmalade." },
    { 10, "The Last Ledger of Saltmarsh", "Peregrine Ashcombe-Lyle", "mystery", 2021, 599, fmt(E, "lcp"), "Ninth Lantern Books",
      "An accountant dies at his desk with the books perfectly balanced. That is the first thing that looks wrong." },

    { 11, "Orbit of the Ninth Lantern", "Kaveh Lindqvist-Oro", "scifi", 2024, 799, fmt(E, "none"), "Ninth Lantern Books",
      "Eight beacons guide ships home through the Tarrow Drift. The crew of the Marigold has just found a ninth." },
    { 12, "The Moss Engines of Tarrow", "Yevgenia Hartsdale", "scifi", 2023, 699, fmt(E, "none"), "Copperleaf Publishing",
      "On a world where machines are grown rather than built, an apprentice gardener is asked to repair a war." },
    { 13, "Starlings Over a Drowned Moon", "Kaveh Lindqvist-Oro", "scifi", 2025, 899, fmt(E, "adobe"), "Ninth Lantern Books",
      "The sequel to Orbit of the Ninth Lantern: the Marigold returns to a moon that is no longer where they left it." },
    { 14, "The Dragon Who Kept Bees", "Wilhelmina Tuckfield-Raye", "scifi", 2022, 549, fmt(E, "none", P, "none"), "Larkfield Press",
      "A gentle fantasy about an elderly dragon, forty hives and the village that learns not to be afraid of either." },
    { 15, "Signal from Hollow Nine", "Idris Calloway-Venn", "scifi", 2021, 649, fmt(E, "none"), "Copperleaf Publishing",
      "A mining station goes quiet for a year, then sends one message: a recipe." },

    { 16, "Letters to a Lighthouse in June", "Rosalind Tremaine-Okafor", "romance", 2024, 499, fmt(E, "none"), "Tidewater & Finch",
      "She writes to the lighthouse as a joke. Somebody writes back." },
    { 17, "The Trouble with Tuesdays in Verona Creek", "Calla Whitlock-Sato", "romance", 2023, 449, fmt(E, "none"), "Halloway Street Editions",
      "Every Tuesday the new vet double-books the only good table in town. Every Tuesday the florist is already sitting at it." },
    { 18, "Second Chances at the Honeywell Inn", "Rosalind Tremaine-Okafor", "romance", 2025, 599, fmt(E, "lcp"), "Tidewater & Finch",
      "He left the inn, and her, ten summers ago. Now he is back, and he has booked the worst room on purpose." },
    { 19, "A Duke, a Dog and a Dreadful Storm", "Beatrix Fallowfield-Nwosu", "romance", 2022, 399, fmt(E, "none"), "Brackenmoor House",
      "A carriage in a ditch, one very wet duke, and a dog who has already decided how this will end." },

    { 20, "Salt, Sail and Silver: The Harbour Towns of Old Merrowby", "Lucan Abernathy-Shah", "history", 2020, 1299, fmt(E, "none", P, "none"), "Brackenmoor House",
      "How three small harbours grew rich on salt, quarrelled over silver and were nearly forgotten." },
    { 21, "The Postmistresses of Merrowby", "Ottilie Grangeworth", "history", 2023, 999, fmt(E, "none"), "Halloway Street Editions",
      "The women who ran the post offices of a coastal county, and quietly ran much else besides." },
    { 22, "Bread and Bridges: A Short History of Market Days", "Emeric Stanhope-Diallo", "history", 2021, 899, fmt(P, "adobe"), "Copperleaf Publishing",
      "Why towns grew where the bread was sold, and what happened when the bridge moved." },
    { 23, "Mapmakers of the Northern Fens", "Ottilie Grangeworth", "history", 2024, 1099, fmt(E, "none"), "Halloway Street Editions",
      "Two centuries of people trying to draw a landscape that would not hold still." },
    { 24, "The Year Without a Harvest Fair", "Lucan Abernathy-Shah", "history", 2022, 949, fmt(E, "unknown"), "Brackenmoor House",
      "One cancelled fair, told through the letters of the people who had been counting on it." },

    { 25, "The Patient Tide: How Estuaries Think", "Saoirse Fenwick-Mbeki", "science", 2024, 1199, fmt(E, "none"), "Larkfield Press",
      "A year spent on one muddy river mouth, and what it teaches about slow change." },
    { 26, "Small Skies: A Field Guide to Backyard Weather", "Tomasz Elderkin", "science", 2023, 899, fmt(E, "none", P, "lcp"), "Copperleaf Publishing",
      "Read the clouds over your own roof: forty kinds of weather you can watch from a garden chair." },
    { 27, "Why Moss Always Wins", "Saoirse Fenwick-Mbeki", "science", 2025, 999, fmt(E, "none"), "Larkfield Press",
      "The oldest land plants are still here, still spreading and still in no hurry at all." },
    { 28, "The Arithmetic of Honeycombs", "Priyanka Holloway-Brandt", "science", 2022, 1099, fmt(P, "lcp"), "Tidewater & Finch",
      "Why bees build hexagons, and the long human argument about whether they know it." },
    { 29, "After Dusk: The Secret Lives of Garden Moths", "Tomasz Elderkin", "science", 2021, 799, fmt(E, "none"), "Copperleaf Publishing",
      "Leave a light on, sit quietly, and meet the other half of the garden." },

    { 30, "One Pot, One Lantern: Suppers for Small Kitchens", "Nell Ravenscroft-Ito", "cooking", 2024, 1499, fmt(E, "none", P, "none"), "Brackenmoor House",
      "Eighty suppers that need one pot, one burner and very little washing up." },
    { 31, "The Sourdough Almanac of Brackenmoor", "Barnaby Quillfeather", "cooking", 2023, 1299, fmt(E, "none"), "Brackenmoor House",
      "A loaf for every month of the year, with notes on what to do when it goes wrong." },
    { 32, "Preserves from a Windy Garden", "Nell Ravenscroft-Ito", "cooking", 2022, 999, fmt(E, "adobe"), "Brackenmoor House",
      "Jams, pickles and chutneys from whatever survived the weather." },
    { 33, "Sunday Soups of Thistledown", "Agnes Merriweather-Lund", "cooking", 2025, 899, fmt(E, "none"), "Larkfield Press",
      "Fifty-two soups, one for each Sunday, from a village that takes its soup seriously." },

    -- Public-domain classics, by their real authors.
    { 34, "Pride and Prejudice", "Jane Austen", "classics", 1813, 0, fmt(E, "none"), "Larkfield Classics",
      "Elizabeth Bennet, Mr Darcy and the most famous misjudged first impression in English fiction." },
    { 35, "Frankenstein", "Mary Shelley", "classics", 1818, 0, fmt(E, "none"), "Larkfield Classics",
      "A young scientist makes a living creature and cannot bear what he has made." },
    { 36, "The Adventures of Sherlock Holmes", "Arthur Conan Doyle", "classics", 1892, 99, fmt(E, "none", P, "none"), "Larkfield Classics",
      "Twelve cases for the detective of Baker Street, told by his friend Dr Watson." },
    { 37, "Jane Eyre", "Charlotte Brontë", "classics", 1847, 0, fmt(E, "none"), "Larkfield Classics",
      "An orphaned governess, a house with a secret and a heroine who will not be talked down to." },
    { 38, "Moby-Dick", "Herman Melville", "classics", 1851, 99, fmt(E, "none"), "Larkfield Classics",
      "Captain Ahab hunts the white whale that took his leg, and takes his whole ship with him." },
    { 39, "A Tale of Two Cities", "Charles Dickens", "classics", 1859, 199, fmt(E, "lcp"), "Tidewater & Finch",
      "London and Paris in the years of the French Revolution. (This shop's edition is copy-protected.)" },
    { 40, "The Time Machine", "H. G. Wells", "classics", 1895, 0, fmt(E, "none"), "Larkfield Classics",
      "A Victorian inventor travels to the year 802,701 and does not much like what he finds." },
}

local FEATURED = { 1, 11, 3, 25, 30, 6, 34, 16 }
local BESTSELLERS = { 7, 13, 14, 19, 31, 36, 9, 10 }
-- What reader@example.com has bought: two of these are copy-protected.
local PURCHASES = {
    { 7, "2026-10-02" }, { 14, "2026-09-18" }, { 3, "2026-08-30" },
    { 34, "2026-08-11" }, { 13, "2026-07-05" }, { 30, "2026-06-21" },
}

local function bookId(n)
    return string.format("mock-%03d", n)
end

local function buildCatalog()
    local list, by_id = {}, {}
    for __, row in ipairs(ROWS) do
        local id = bookId(row[1])
        local book = {
            id = id,
            title = row[2],
            authors = { row[3] },
            categories = { row[4] },
            published = row[5],
            price = { amount = row[6], currency = "USD" },
            formats = row[7],
            publisher = row[8],
            blurb = row[9],
            language = "en",
            -- Not a real ISBN: the 979-0 range belongs to printed music.
            isbn = string.format("97900000%05d", row[1]),
            url = BASE_URL .. id,
            cover = nil, -- the UI draws a placeholder cover
        }
        table.insert(list, book)
        by_id[id] = book
    end
    return list, by_id
end

local ERRORS = {
    offline = _("You're offline. Connect to Wi-Fi and try again."),
    server = _("The store didn't answer. Please try again in a moment."),
    session = _("You've been signed out. Please sign in again."),
}

local Mock = Provider:extend{
    id = "mock",
    name = _("Demo store"),
    latency = 0.4,
    page_size = 10,
    fail_next = nil,
    corrupt_next_download = nil,
    signed_in = false,
}

function Mock:init()
    self.catalog, self.by_id = buildCatalog()
    self.purchases = {}
    for __, p in ipairs(PURCHASES) do
        table.insert(self.purchases, { id = bookId(p[1]), purchased = p[2] })
    end
end

function Mock:capabilities()
    return {
        search = true,
        browse = true,
        library = true,
        download = true,
        purchase_handoff = true,
        sign_in = true,
    }
end

-- Runs `fn` after the pretend network delay (at once when latency is 0).
function Mock:_later(fn)
    if self.latency and self.latency > 0 then
        UIManager:scheduleIn(self.latency, fn)
    else
        fn()
    end
end

-- Answers a call: with the injected failure if one is waiting, else with `result`/`err`.
function Mock:_answer(callback, result, err)
    self:_later(function()
        local kind = self.fail_next
        if kind then
            self.fail_next = nil
            return callback(nil, ERRORS[kind] or ERRORS.server)
        end
        callback(result, err)
    end)
end

function Mock:_pick(numbers)
    local list = {}
    for __, n in ipairs(numbers) do
        table.insert(list, self.by_id[bookId(n)])
    end
    return list
end

function Mock:_page(list, page)
    page = math.max(1, math.floor(tonumber(page) or 1))
    local first = (page - 1) * self.page_size + 1
    local items = {}
    for i = first, math.min(#list, first + self.page_size - 1) do
        table.insert(items, list[i])
    end
    return {
        items = items,
        page = page,
        total = #list,
        has_more = first + self.page_size - 1 < #list,
    }
end

function Mock:home(callback)
    local newest = {}
    for __, book in ipairs(self.catalog) do
        table.insert(newest, book)
    end
    table.sort(newest, function(a, b)
        if a.published ~= b.published then return a.published > b.published end
        return a.id < b.id
    end)
    local new = {}
    for i = 1, 8 do new[i] = newest[i] end
    self:_answer(callback, {
        featured = self:_pick(FEATURED),
        new = new,
        bestsellers = self:_pick(BESTSELLERS),
    })
end

function Mock:categories(callback)
    local list = {}
    for __, c in ipairs(CATEGORIES) do
        table.insert(list, { id = c.id, title = c.title })
    end
    self:_answer(callback, list)
end

function Mock:browse(category_id, page, callback)
    local known = false
    for __, c in ipairs(CATEGORIES) do
        if c.id == category_id then known = true end
    end
    if not known then
        return self:_answer(callback, nil, _("That section couldn't be found."))
    end
    local list = {}
    for __, book in ipairs(self.catalog) do
        if book.categories[1] == category_id then table.insert(list, book) end
    end
    self:_answer(callback, self:_page(list, page))
end

function Mock:search(query, page, callback)
    local needle = util.trim(tostring(query or "")):lower()
    local list = {}
    if needle ~= "" then
        for __, book in ipairs(self.catalog) do
            if book.title:lower():find(needle, 1, true)
                    or book.authors[1]:lower():find(needle, 1, true) then
                table.insert(list, book)
            end
        end
    end
    self:_answer(callback, self:_page(list, page))
end

function Mock:book(id, callback)
    local book = self.by_id[id]
    if not book then
        return self:_answer(callback, nil, _("That book couldn't be found."))
    end
    self:_answer(callback, book)
end

function Mock:purchaseHandoff(book, callback)
    local known = type(book) == "table" and self.by_id[book.id]
    if not known then
        return self:_answer(callback, nil, _("That book couldn't be found."))
    end
    self:_answer(callback, {
        url = BASE_URL .. known.id,
        note = _("Scan this with your phone to see the book's page (this is a demo, so nothing can be bought)."),
    })
end

function Mock:signIn(credentials, callback)
    local email = type(credentials) == "table" and util.trim(tostring(credentials.email or "")):lower() or ""
    local password = type(credentials) == "table" and credentials.password or nil
    if email ~= ACCOUNT or type(password) ~= "string" or password == "" then
        return self:_answer(callback, nil, _("That email or password isn't right. Please try again."))
    end
    self:_later(function()
        local kind = self.fail_next
        if kind then
            self.fail_next = nil
            return callback(nil, ERRORS[kind] or ERRORS.server)
        end
        self.signed_in = true
        callback({ account = ACCOUNT, token = TOKEN_PREFIX .. tostring(os.time()) })
    end)
end

function Mock:restoreSession(session)
    if type(session) == "table" and type(session.token) == "string"
            and session.token:sub(1, #TOKEN_PREFIX) == TOKEN_PREFIX then
        self.signed_in = true
        return true
    end
    return false
end

function Mock:signOut()
    self.signed_in = false
end

--- Pretends the reader has just bought book `id` on their phone (for demos and tests).
function Mock:addPurchase(id)
    if not self.by_id[id] then return false end
    for __, p in ipairs(self.purchases) do
        if p.id == id then return true end
    end
    table.insert(self.purchases, 1, { id = id, purchased = os.date("%Y-%m-%d") })
    return true
end

function Mock:_owns(id)
    for __, p in ipairs(self.purchases) do
        if p.id == id then return true end
    end
    return false
end

function Mock:library(callback)
    if not self.signed_in then
        return self:_answer(callback, nil, _("Please sign in to see your books."))
    end
    local list = {}
    for __, p in ipairs(self.purchases) do
        local item = {}
        for k, v in pairs(self.by_id[p.id]) do item[k] = v end
        item.purchased = p.purchased
        table.insert(list, item)
    end
    self:_answer(callback, list)
end

local function xml(text)
    return (tostring(text):gsub("[&<>\"]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

--- Writes a small, valid EPUB for `book` at `path`.
-- @treturn bool true when the file was written
function Mock.buildEpub(path, book)
    local title, author = xml(book.title), xml(book.authors[1] or "")
    local epub = Archiver.Writer:new{}
    if not epub:open(path, "epub") then return false end
    local mtime = os.time()
    local ok = true
    local function add(name, content)
        ok = ok and epub:addFileFromMemory(name, content, mtime) == true
    end
    -- The mimetype comes first and is stored, not compressed: that is what makes a
    -- zip file an EPUB.
    epub:setZipCompression("store")
    add("mimetype", "application/epub+zip")
    epub:setZipCompression("deflate")
    add("META-INF/container.xml", [[
<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>]])
    add("OEBPS/content.opf", string.format([[
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
    <dc:title>%s</dc:title>
    <dc:creator opf:role="aut">%s</dc:creator>
    <dc:language>%s</dc:language>
    <dc:publisher>%s</dc:publisher>
    <dc:identifier id="bookid">urn:khome-mock-store:%s</dc:identifier>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
    <item id="title" href="title.xhtml" media-type="application/xhtml+xml"/>
    <item id="chapter1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="title"/>
    <itemref idref="chapter1"/>
  </spine>
</package>]], title, author, xml(book.language or "en"), xml(book.publisher or ""), xml(book.id)))
    add("OEBPS/toc.ncx", string.format([[
<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head>
    <meta name="dtb:uid" content="urn:khome-mock-store:%s"/>
    <meta name="dtb:depth" content="1"/>
    <meta name="dtb:totalPageCount" content="0"/>
    <meta name="dtb:maxPageNumber" content="0"/>
  </head>
  <docTitle><text>%s</text></docTitle>
  <navMap>
    <navPoint id="np1" playOrder="1"><navLabel><text>%s</text></navLabel><content src="title.xhtml"/></navPoint>
    <navPoint id="np2" playOrder="2"><navLabel><text>Chapter 1</text></navLabel><content src="chapter1.xhtml"/></navPoint>
  </navMap>
</ncx>]], xml(book.id), title, title))
    add("OEBPS/style.css", "body { margin: 5%; }\nh1, h2 { text-align: center; }\np.author { text-align: center; font-style: italic; }\n")
    add("OEBPS/title.xhtml", string.format([[
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>%s</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
<body>
<h1>%s</h1>
<p class="author">%s</p>
<p>%s</p>
</body>
</html>]], title, title, author, xml(book.blurb or "")))
    add("OEBPS/chapter1.xhtml", string.format([[
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Chapter 1</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
<body>
<h2>Chapter 1</h2>
<p>This is a sample copy of “%s” from the khome demo store. The demo store is not a real shop: it exists so that the Store can be built and tested without a connection to one.</p>
<p>A book you buy from a real shop arrives the same way this one did: it is downloaded, checked, and placed in your library, ready to open.</p>
<p>That is all there is to read here. Close this book whenever you like.</p>
</body>
</html>]], title))
    epub:close()
    return ok
end

local function sha256File(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return sha2.sha256(data)
end

function Mock:download(item, dest_dir, progress_cb, callback)
    if not self.signed_in then
        return self:_answer(callback, nil, _("Please sign in to download your books."))
    end
    local book = type(item) == "table" and type(item.book) == "table" and self.by_id[item.book.id]
    if not book or not self:_owns(book.id) then
        return self:_answer(callback, nil, _("This book isn't in your purchases."))
    end
    local entry = Provider.formatEntry(book, item.format)
    if not entry or entry.drm ~= "none" then
        return self:_answer(callback, nil, _("This book uses copy protection and can't be read here."))
    end
    if item.format ~= "EPUB" then
        -- The demo shop only has EPUB files on its shelves.
        return self:_answer(callback, nil, _("The demo store only has this book as an EPUB."))
    end
    local kind = self.fail_next
    if kind then
        self.fail_next = nil
        return self:_later(function() callback(nil, ERRORS[kind] or ERRORS.server) end)
    end

    local path = dest_dir .. "/" .. item.filename
    local steps, step = 4, 0
    local function tick()
        step = step + 1
        if step < steps then
            if progress_cb then progress_cb(step / steps) end
            return self:_later(tick)
        end
        if not Mock.buildEpub(path, book) then
            os.remove(path)
            return callback(nil, _("The book couldn't be saved. Check that there is free space and try again."))
        end
        local sha256 = sha256File(path)
        if self.corrupt_next_download then
            self.corrupt_next_download = nil
            local f = io.open(path, "ab")
            if f then
                f:write("damaged in transit")
                f:close()
            end
        end
        if progress_cb then progress_cb(1) end
        callback({ path = path, sha256 = sha256 })
    end
    if progress_cb then progress_cb(0) end
    self:_later(tick)
end

return Mock
