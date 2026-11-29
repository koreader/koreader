--[[--
The Store, as the UI sees it.

This is the only module the Store screens need. It picks the active provider, runs
every answer through the DRM-free gate (`khomestore_filter`), remembers the front page
for a while, keeps the sign-in session, and puts downloads safely into the library.

    local store = ui.khomestore.store        -- made by the plugin (or Store:new{} in tests)

The provider itself is never handed out: there is no field or method on a store object
that returns it or anything it said unfiltered. A copy-protected title cannot come out
of here, whatever the UI asks for.

## Calling conventions

- Everything that may take time ends in a callback: `cb(result, err)`. Exactly one of
  the two is set. `err` is one plain sentence, ready to show.
- A callback may run before the call returns (cached and instant answers). Don't rely
  on either order.
- Results belong to the store: read them, don't change them.

## Front page, browsing, searching

    store:sections(cb)             -- { { id = "featured", title = "Featured", items = {book, …} }, … }
                                   --   ids: "featured", "new", "bestsellers"; empty sections are left out
    store:categories(cb)           -- { { id = "fiction", title = "Fiction" }, … }
    store:browse(category_id, page, cb)   -- { items = {book, …}, page = n, has_more = bool, next_page = n+1 or nil }
    store:search(query, page, cb)         -- same shape; pages start at 1; ask for `next_page` to continue
                                   --   (hidden titles make pages uneven, and the last one may be empty)
    store:book(id, cb)             -- the full book record (schema: khomestore_provider)
    store:refresh()                -- forget the remembered front page and categories

## Buying

    store:buyLink(book, cb)        -- { url = "https://…", note = "one line for under the QR code" }

Show `url` as a QR code. Never ask for card details.

## The reader's own books

    store:signIn({ email = "…", password = "…" }, cb)   -- { account = "name to show", remembered = bool }
    store:signOut()
    store:isSignedIn()             -- bool
    store:account()                -- the name to show, or nil
    store:myBooks(cb)              -- { items = {book, …}, hidden_count = n, note = "2 purchases use copy protection…" or nil }
    store:download(book, progress_cb, cb [, format])
                                   -- progress_cb(fraction 0..1); cb({ path = "/…/Title - Author.epub", format = "EPUB" })
                                   -- on success the event "KhomeLibraryChanged" (path) is broadcast
    store:localPath(book)          -- where an earlier download of this book is, or nil

## Free catalogs

    store:opdsCatalogs()           -- { { id, title, description, url, needs_login, login_note }, … }
    store:ensureOpdsCatalogs(ui)   -- add them to the OPDS catalog list (idempotent)
    store:openOpdsCatalog(ui, catalog)   -- true, or false + one sentence

## The provider

    store:providerId()             -- "curated" | "mock" | "ebookscom"
    store:providerName()           -- a name a reader may see
    store:capabilities()           -- { search, browse, library, download, purchase_handoff, sign_in }: hide what is false
    store:setProvider(id)          -- switch (saved in the setting `khome_store_provider`)

The provider is chosen by the setting `khome_store_provider`; when it is unset the
curated picks are used, or the demo store when the environment has KHOME_STORE_MOCK=1.

Display helpers: `Store.formatPrice(price)`, `Store.formatAuthors(book)`,
`Store.readableFormats(book)`.
--]]

local Curated = require("khomestore_curated")
local Device = require("device")
local EbooksCom = require("khomestore_ebookscom")
local Event = require("ui/event")
local Filter = require("khomestore_filter")
local Mock = require("khomestore_mock")
local Opds = require("khomestore_opds")
local Provider = require("khomestore_provider")
local Secrets = require("khomestore_secrets")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local sha2 = require("ffi/sha2")
local util = require("util")
local _ = require("gettext")

local PROVIDERS = {
    mock = Mock,
    curated = Curated,
    ebookscom = EbooksCom,
}
local DEFAULT_PROVIDER = "curated"
local SETTING_PROVIDER = "khome_store_provider"
local SETTING_DOWNLOADS = "khome_store_downloads"
local SETTING_PARTIAL = "khome_store_partial"
local DEFAULT_TTL = 15 * 60
-- How many pages in a row may turn out empty after filtering before we stop looking.
local MAX_EMPTY_PAGES = 3

local SECTIONS = {
    { id = "featured", title = _("Featured") },
    { id = "new", title = _("New") },
    { id = "bestsellers", title = _("Bestsellers") },
}

local ERR_GENERIC = _("The store couldn't do that. Please try again.")
local ERR_NOT_HERE = _("This book isn't available here.")
local ERR_PROTECTED = _("This book uses copy protection and can't be read here.")
local ERR_NOT_FOUND = _("That book couldn't be found.")
local ERR_NOT_OWNED = _("This book isn't one of the purchases you can read here.")
local ERR_NO_SECTION = _("That section couldn't be found.")
local ERR_ALREADY = _("This book is already in your library.")
local ERR_BUSY = _("This book is already downloading.")
local ERR_NO_FOLDER = _("Your library folder couldn't be found. Choose it in Settings and try again.")
local ERR_DAMAGED = _("The download was damaged, so it was removed. Please try again.")
local ERR_INCOMPLETE = _("The download didn't finish. Please try again.")
local ERR_SAVE = _("The book couldn't be saved. Check that there is free space and try again.")
local ERR_NO_LINK = _("This book can't be bought from here right now.")
local ERR_CREDENTIALS = _("Enter your email and password.")
local ERR_SWITCHED = _("The store changed while loading. Please try again.")
local DEFAULT_BUY_NOTE = _("Scan this with your phone to buy the book.")

-- Everything a store object knows lives here, out of the UI's reach: the table is
-- local to this file and keyed by the store object.
local PRIVATE = setmetatable({}, { __mode = "k" })

local Store = {}
Store.__index = Store

Store.formatPrice = Provider.formatPrice
Store.formatAuthors = Provider.formatAuthors
Store.readableFormats = Provider.readableFormats

local function configuredProviderId()
    local id = G_reader_settings:readSetting(SETTING_PROVIDER)
    if type(id) == "string" and PROVIDERS[id] then return id end
    if os.getenv("KHOME_STORE_MOCK") == "1" then return "mock" end
    return DEFAULT_PROVIDER
end

local function resetMemory(s)
    s.cache = {}
    s.vetted = {} -- id -> the provider's own record, for books that passed the gate
    s.owned = {}  -- id -> the provider's own record, for readable purchases
end

local function restoreSession(s)
    s.session = nil
    local caps = s.provider:capabilities()
    if not (type(caps) == "table" and caps.sign_in) then return end
    local session = Secrets.load()
    if type(session) == "table" and session.provider == s.provider_id
            and type(session.token) == "string" then
        local ok, accepted = pcall(s.provider.restoreSession, s.provider, session)
        if ok and accepted then s.session = session end
    end
end

local function installProvider(s, id, instance)
    if not instance then
        local class = PROVIDERS[id]
        local options = {}
        for k, v in pairs(s.provider_options[id] or {}) do options[k] = v end
        instance = class:new(options)
    end
    s.provider = instance
    s.provider_id = id
    s.generation = s.generation + 1
    s.downloading = {}
    resetMemory(s)
    restoreSession(s)
end

--- Makes a store.
-- @param opts optional table:
--   `provider`          id to use instead of the configured one
--   `provider_instance` a ready provider object (tests); `provider` then names it
--   `provider_options`  { [id] = { options for that provider } }, e.g. { mock = { latency = 0 } }
--   `library_dir`       folder for downloads instead of the reader's library folder
--   `cache_ttl`         seconds the front page and categories are remembered (default 900)
--   `now`               function returning the time in seconds (tests)
function Store:new(opts)
    opts = opts or {}
    local store = setmetatable({}, self)
    local s = {
        provider_options = opts.provider_options or {},
        library_dir = opts.library_dir,
        cache_ttl = opts.cache_ttl or DEFAULT_TTL,
        now = opts.now or os.time,
        generation = 0,
    }
    PRIVATE[store] = s
    local id = opts.provider
    if opts.provider_instance then
        id = id or opts.provider_instance.id or "custom"
    elseif not (type(id) == "string" and PROVIDERS[id]) then
        id = configuredProviderId()
    end
    installProvider(s, id, opts.provider_instance)
    return store
end

-- ---------------------------------------------------------------------------
-- Talking to the provider
-- ---------------------------------------------------------------------------

local function sentence(err)
    if type(err) == "string" and err ~= "" then return err end
    return ERR_GENERIC
end

-- Calls provider[method](provider, unpack(args), callback) so that `cb` is called
-- exactly once, a broken provider can't take the UI down with it, and an answer that
-- arrives after the provider was switched is thrown away.
local function call(s, method, args, cb)
    local provider, generation = s.provider, s.generation
    local done = false
    local function once(result, err)
        if done then return end
        done = true
        if s.generation ~= generation then
            return cb(nil, ERR_SWITCHED)
        end
        if result == nil then
            return cb(nil, sentence(err))
        end
        cb(result)
    end
    local n = #args
    args[n + 1] = once
    local fn = provider[method]
    if type(fn) ~= "function" then
        return once(nil, Provider.NOT_SUPPORTED)
    end
    local ok, problem = pcall(fn, provider, unpack(args, 1, n + 1))
    if not ok then
        if done then
            -- The provider had already answered: the error is the caller's own, from
            -- inside its callback. Let it be seen.
            error(problem, 0)
        end
        -- Never log what was passed in: it may be a password.
        logger.warn("khomestore: the provider failed in", method)
        once(nil, ERR_GENERIC)
    end
end

local function remember(s, books)
    for __, book in ipairs(books) do
        s.vetted[book.id] = book
    end
    return books
end

local function cached(s, key)
    local entry = s.cache[key]
    if entry and s.now() - entry.at < s.cache_ttl and s.now() >= entry.at then
        return entry.value
    end
    s.cache[key] = nil
end

local function keep(s, key, value)
    s.cache[key] = { at = s.now(), value = value }
    return value
end

-- ---------------------------------------------------------------------------
-- Provider
-- ---------------------------------------------------------------------------

--- The active provider's id: "curated", "mock" or "ebookscom".
function Store:providerId()
    return PRIVATE[self].provider_id
end

--- A name for the active provider that a reader may see.
function Store:providerName()
    return PRIVATE[self].provider.name or ""
end

--- What the active provider can do (a fresh table of booleans).
function Store:capabilities()
    local out = {
        search = false, browse = false, library = false,
        download = false, purchase_handoff = false, sign_in = false,
    }
    local ok, caps = pcall(PRIVATE[self].provider.capabilities, PRIVATE[self].provider)
    if ok and type(caps) == "table" then
        for k in pairs(out) do out[k] = caps[k] == true end
    end
    return out
end

--- Switches to another provider and remembers the choice.
-- Everything remembered from the old one (front page, sign-in state) is dropped.
-- @treturn bool false when `id` isn't a known provider
function Store:setProvider(id)
    local s = PRIVATE[self]
    if type(id) ~= "string" or not PROVIDERS[id] then return false end
    G_reader_settings:saveSetting(SETTING_PROVIDER, id)
    if id == s.provider_id and getmetatable(s.provider) == PROVIDERS[id] then return true end
    pcall(s.provider.signOut, s.provider)
    installProvider(s, id)
    return true
end

--- Forgets the remembered front page and categories, so the next call asks again.
function Store:refresh()
    PRIVATE[self].cache = {}
end

-- ---------------------------------------------------------------------------
-- Front page, browsing, searching
-- ---------------------------------------------------------------------------

--- The front page: a list of sections, each `{ id, title, items = {book, …} }`.
function Store:sections(cb)
    local s = PRIVATE[self]
    local hit = cached(s, "sections")
    if hit then return cb(hit) end
    call(s, "home", {}, function(result, err)
        if not result then return cb(nil, err) end
        local filtered = Filter.home(result)
        local list = {}
        for __, def in ipairs(SECTIONS) do
            local items = filtered[def.id]
            if items and #items > 0 then
                table.insert(list, { id = def.id, title = def.title, items = remember(s, items) })
            end
        end
        cb(keep(s, "sections", list))
    end)
end

--- The categories: `{ { id, title }, … }`.
function Store:categories(cb)
    local s = PRIVATE[self]
    local hit = cached(s, "categories")
    if hit then return cb(hit) end
    call(s, "categories", {}, function(result, err)
        if not result then return cb(nil, err) end
        local list = {}
        if type(result) == "table" then
            for __, c in ipairs(result) do
                if type(c) == "table" and type(c.id) == "string" and type(c.title) == "string" then
                    table.insert(list, { id = c.id, title = c.title })
                end
            end
        end
        cb(keep(s, "categories", list))
    end)
end

local function paged(s, method, key, page, cb)
    page = math.max(1, math.floor(tonumber(page) or 1))
    local skipped = 0
    local function fetch(p)
        call(s, method, { key, p }, function(result, err)
            if not result then return cb(nil, err) end
            local out = Filter.page(result)
            out.page = p
            remember(s, out.items)
            if #out.items == 0 and out.has_more and skipped < MAX_EMPTY_PAGES then
                -- Everything on this page was hidden: look at the next one instead of
                -- showing an empty page.
                skipped = skipped + 1
                return fetch(p + 1)
            end
            if out.has_more then out.next_page = p + 1 end
            cb(out)
        end)
    end
    fetch(page)
end

--- One page of a category: `{ items, page, has_more, next_page }`.
function Store:browse(category_id, page, cb)
    if type(category_id) ~= "string" or category_id == "" then
        return cb(nil, ERR_NO_SECTION)
    end
    paged(PRIVATE[self], "browse", category_id, page, cb)
end

--- One page of search results (same shape as `browse`). An empty query finds nothing.
function Store:search(query, page, cb)
    query = util.trim(tostring(query or ""))
    if query == "" then
        return cb({ items = {}, page = 1, has_more = false })
    end
    paged(PRIVATE[self], "search", query, page, cb)
end

--- The full record of one book. A copy-protected or unknown book gives an error.
function Store:book(id, cb)
    local s = PRIVATE[self]
    if type(id) ~= "string" or id == "" then return cb(nil, ERR_NOT_FOUND) end
    call(s, "book", { id }, function(result, err)
        if not result then return cb(nil, err) end
        local book = Filter.book(result)
        if not book or book.id ~= id then
            s.vetted[id] = nil
            return cb(nil, ERR_NOT_HERE)
        end
        s.vetted[id] = book
        cb(book)
    end)
end

-- ---------------------------------------------------------------------------
-- Buying
-- ---------------------------------------------------------------------------

--- The link the reader opens on their phone to buy `book`: `{ url, note }`.
-- Only the book's id is trusted: the link is made from the provider's own record.
function Store:buyLink(book, cb)
    local s = PRIVATE[self]
    local id = type(book) == "table" and book.id
    if type(id) ~= "string" or id == "" then return cb(nil, ERR_NOT_FOUND) end
    local function handoff(record)
        call(s, "purchaseHandoff", { record }, function(result, err)
            if not result then return cb(nil, err) end
            if type(result) ~= "table" or type(result.url) ~= "string"
                    or not result.url:match("^https://[^%s]+$") then
                return cb(nil, ERR_NO_LINK)
            end
            cb({
                url = result.url,
                note = type(result.note) == "string" and result.note ~= "" and result.note or DEFAULT_BUY_NOTE,
            })
        end)
    end
    if s.vetted[id] then return handoff(s.vetted[id]) end
    self:book(id, function(record, err)
        if not record then return cb(nil, err) end
        handoff(record)
    end)
end

-- ---------------------------------------------------------------------------
-- Signing in, the reader's purchases
-- ---------------------------------------------------------------------------

--- Signs in with `{ email = "…", password = "…" }`. Answers `{ account, remembered }`;
-- `remembered` is false when the session couldn't be saved for next time.
-- The password is handed to the provider and kept nowhere.
function Store:signIn(credentials, cb)
    local s = PRIVATE[self]
    if type(credentials) ~= "table" or type(credentials.email) ~= "string"
            or type(credentials.password) ~= "string"
            or util.trim(credentials.email) == "" or credentials.password == "" then
        return cb(nil, ERR_CREDENTIALS)
    end
    local email = util.trim(credentials.email)
    local provider_id = s.provider_id
    call(s, "signIn", { { email = email, password = credentials.password } }, function(result, err)
        if not result then return cb(nil, err) end
        if type(result) ~= "table" or type(result.token) ~= "string" or result.token == "" then
            return cb(nil, ERR_GENERIC)
        end
        s.session = {
            provider = provider_id,
            account = type(result.account) == "string" and result.account ~= "" and result.account or email,
            token = result.token,
        }
        s.owned = {}
        local remembered = Secrets.save(s.session)
        cb({ account = s.session.account, remembered = remembered })
    end)
end

--- Signs out and forgets the saved session.
function Store:signOut()
    local s = PRIVATE[self]
    pcall(s.provider.signOut, s.provider)
    s.session = nil
    s.owned = {}
    Secrets.clear()
end

--- True when a reader is signed in to the active provider.
function Store:isSignedIn()
    return PRIVATE[self].session ~= nil
end

--- The signed-in account's name (usually an email address), or nil.
function Store:account()
    local session = PRIVATE[self].session
    return session and session.account or nil
end

local function fetchLibrary(s, cb)
    call(s, "library", {}, function(result, err)
        if not result then return cb(nil, err) end
        local out = Filter.library(result)
        s.owned = {}
        for __, book in ipairs(out.items) do
            s.owned[book.id] = book
        end
        cb(out)
    end)
end

--- The reader's purchases that can be read here:
-- `{ items = {book, …}, hidden_count = n, note = "…" or nil }`.
-- `note` is the line to show when copy-protected purchases were left out.
function Store:myBooks(cb)
    fetchLibrary(PRIVATE[self], cb)
end

-- ---------------------------------------------------------------------------
-- Downloads
-- ---------------------------------------------------------------------------

--- The folder downloads go to: the reader's library folder.
function Store:libraryDir()
    local s = PRIVATE[self]
    return s.library_dir or G_reader_settings:readSetting("home_dir") or Device.home_dir
end

local function exists(path)
    return lfs.attributes(path, "mode") ~= nil
end

local function downloadKey(s, id)
    return s.provider_id .. ":" .. id
end

--- Where an earlier download of `book` is, or nil when there is none (or the file has
-- since been moved or deleted).
function Store:localPath(book)
    local s = PRIVATE[self]
    local id = type(book) == "table" and book.id
    if type(id) ~= "string" then return nil end
    local map = G_reader_settings:readSetting(SETTING_DOWNLOADS)
    local path = type(map) == "table" and map[downloadKey(s, id)]
    if type(path) == "string" and lfs.attributes(path, "mode") == "file" then
        return path
    end
    return nil
end

local function recordDownload(s, id, path)
    local map = G_reader_settings:readSetting(SETTING_DOWNLOADS)
    if type(map) ~= "table" then map = {} end
    -- Forget files that are gone, so the list can't grow for ever.
    for key, old in pairs(map) do
        if type(old) ~= "string" or not exists(old) then map[key] = nil end
    end
    map[downloadKey(s, id)] = path
    G_reader_settings:saveSetting(SETTING_DOWNLOADS, map)
end

-- Temporary files of downloads that are running right now, in any store object.
local ACTIVE_PARTS = {}

local function notePartial(part, running)
    ACTIVE_PARTS[part] = running or nil
    local map = G_reader_settings:readSetting(SETTING_PARTIAL)
    if type(map) ~= "table" then map = {} end
    map[part] = running or nil
    if next(map) == nil then
        G_reader_settings:delSetting(SETTING_PARTIAL)
    else
        G_reader_settings:saveSetting(SETTING_PARTIAL, map)
    end
end

-- Removes what interrupted downloads left behind (khome was closed or lost power
-- half-way). Only files we noted down ourselves are touched.
local function sweepPartials()
    local map = G_reader_settings:readSetting(SETTING_PARTIAL)
    if type(map) ~= "table" then return end
    local stale = {}
    for part in pairs(map) do
        if not ACTIVE_PARTS[part] then table.insert(stale, part) end
    end
    for __, part in ipairs(stale) do
        if type(part) == "string" and part:sub(-5) == ".part" then os.remove(part) end
        map[part] = nil
    end
    if next(map) == nil then
        G_reader_settings:delSetting(SETTING_PARTIAL)
    elseif #stale > 0 then
        G_reader_settings:saveSetting(SETTING_PARTIAL, map)
    end
end

-- "Title - Author.epub" in `dir`, or "Title - Author (2).epub" … when that name is
-- taken: an existing file is never written over.
local function freePath(dir, book, format)
    local name = book.title
    if book.authors[1] then name = name .. " - " .. book.authors[1] end
    -- Keep it short enough that " (2)" and the extension always fit.
    name = util.fixUtf8(name:sub(1, 150), "")
    local ext = Provider.EXTENSIONS[format]
    for n = 1, 99 do
        local candidate = n == 1 and name or string.format("%s (%d)", name, n)
        local safe = util.getSafeFilename(candidate .. "." .. ext, dir, 200)
        local path = dir .. "/" .. safe
        if not exists(path) and not exists(path .. ".part") then
            return path, safe
        end
    end
end

local function sha256File(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local feed = sha2.sha256()
    while true do
        local chunk = f:read(65536)
        if not chunk then break end
        feed(chunk)
    end
    f:close()
    return feed()
end

local function ensureOwned(s, id, cb)
    if s.owned[id] then return cb(s.owned[id]) end
    fetchLibrary(s, function(out, err)
        if not out then return cb(nil, err) end
        if s.owned[id] then return cb(s.owned[id]) end
        cb(nil, ERR_NOT_OWNED)
    end)
end

--- Downloads a purchased book into the library folder.
--
-- `book` is a record from `myBooks()`. `progress_cb(fraction)` is called with 0..1
-- while it downloads (optional). `format` ("EPUB" or "PDF") is optional: EPUB is
-- chosen when the book has it.
--
-- The file is written under a temporary name, checked (its sha256 when the shop
-- gives one, and that it carries no copy protection), and only then given its real
-- name. A damaged or protected file is deleted. An existing file is never replaced
-- (a second copy gets " (2)" in its name). What an interrupted download left behind
-- is cleared away the next time something is downloaded.
--
-- Answers `{ path = "…", format = "EPUB" }` and broadcasts "KhomeLibraryChanged".
function Store:download(book, progress_cb, cb, format)
    local s = PRIVATE[self]
    local id = type(book) == "table" and book.id
    if type(id) ~= "string" or id == "" then return cb(nil, ERR_NOT_FOUND) end
    if s.downloading[id] then return cb(nil, ERR_BUSY) end
    if self:localPath(book) then return cb(nil, ERR_ALREADY) end
    local dir = self:libraryDir()

    ensureOwned(s, id, function(record, err)
        if not record then return cb(nil, err) end
        local formats = Provider.readableFormats(record)
        local chosen
        for __, f in ipairs(formats) do
            if f == format then chosen = f end
        end
        chosen = chosen or (format == nil and formats[1]) or nil
        if not chosen then
            return cb(nil, #formats == 0 and ERR_PROTECTED or ERR_NOT_HERE)
        end
        if type(dir) ~= "string" or dir == "" or not util.makePath(dir) then
            return cb(nil, ERR_NO_FOLDER)
        end
        if s.downloading[id] then return cb(nil, ERR_BUSY) end
        sweepPartials()
        local final = freePath(dir, record, chosen)
        if not final then return cb(nil, ERR_SAVE) end
        local part = final .. ".part"
        local part_name = part:sub(#dir + 2)
        local finished = false
        local function progress(fraction, ...)
            if finished or not progress_cb then return end
            fraction = tonumber(fraction) or 0
            progress_cb(math.max(0, math.min(1, fraction)), ...)
        end
        local function fail(message)
            os.remove(part)
            notePartial(part, false)
            cb(nil, message)
        end

        s.downloading[id] = true
        notePartial(part, true)
        local generation = s.generation
        local request = { book = record, format = chosen, filename = part_name }
        call(s, "download", { request, dir, progress }, function(result, download_err)
            finished = true
            if s.generation == generation then s.downloading[id] = nil end
            if not result then return fail(download_err) end
            if type(result) ~= "table" or result.path ~= part
                    or lfs.attributes(part, "mode") ~= "file"
                    or (lfs.attributes(part, "size") or 0) == 0 then
                return fail(ERR_INCOMPLETE)
            end
            -- The shop's checksum, from the answer and/or the book record. If the two
            -- disagree, nothing can be trusted.
            local entry = Provider.formatEntry(record, chosen)
            local expected = result.sha256
            if expected ~= nil and type(expected) ~= "string" then return fail(ERR_DAMAGED) end
            if entry and entry.sha256 then
                if expected and expected:lower() ~= entry.sha256:lower() then return fail(ERR_DAMAGED) end
                expected = entry.sha256
            end
            if expected and sha256File(part) ~= expected:lower() then
                return fail(ERR_DAMAGED)
            end
            if Filter.fileLooksProtected(part) then
                return fail(ERR_PROTECTED)
            end
            if exists(final) then
                -- Something took the name while we were downloading: find another.
                final = freePath(dir, record, chosen)
                if not final then return fail(ERR_SAVE) end
            end
            if not os.rename(part, final) then
                return fail(ERR_SAVE)
            end
            notePartial(part, false)
            recordDownload(s, id, final)
            UIManager:broadcastEvent(Event:new("KhomeLibraryChanged", final))
            cb({ path = final, format = chosen })
        end)
    end)
end

-- ---------------------------------------------------------------------------
-- Free catalogs
-- ---------------------------------------------------------------------------

--- The free DRM-free catalogs to offer: `{ { id, title, description, url, needs_login, login_note }, … }`.
function Store:opdsCatalogs()
    return Opds.catalogs()
end

--- Adds those catalogs to KOReader's OPDS catalog list (see `khomestore_opds`).
function Store:ensureOpdsCatalogs(ui)
    return Opds.ensurePresets(ui)
end

--- Opens one of those catalogs in KOReader's OPDS browser.
-- @treturn bool true when opened; otherwise false and one sentence saying why
function Store:openOpdsCatalog(ui, catalog)
    return Opds.open(ui, catalog)
end

return Store
