--[[--
Free catalogs: DRM-free book collections the Store offers from day one.

These are OPDS catalogs, browsed with KOReader's own OPDS feature (the `opds` plugin).
This module only knows which catalogs to offer, puts them into that plugin's list of
catalogs, and opens that plugin's browser at one of them.

    local Opds = require("khomestore_opds")
    Opds.catalogs()                  -- the presets, for the Store's "Free books" list
    Opds.ensurePresets(ui)           -- add missing presets to the reader's catalog list
    Opds.open(ui, preset)            -- browse one

How the `opds` plugin stores its list (plugins/opds.koplugin/main.lua): the settings
file `<settings>/opds.lua`, key `servers`, a list of
`{ title = "…", url = "…", username = …, password = …, … }`. On its first run the key
is missing and the plugin fills it with its own defaults.

`ensurePresets` remembers which presets it has already offered under the key
`khome_presets` in that same file (so the list and the memory are saved together).
A preset is offered once: if the reader deletes it later, it stays deleted.
--]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local _ = require("gettext")

local SEEN_KEY = "khome_presets"

local Opds = {}

--- The catalogs khome preloads. All of them give away books without copy protection.
Opds.presets = {
    {
        id = "gutenberg",
        title = "Project Gutenberg",
        description = _("Tens of thousands of free older books, from classics to curiosities."),
        url = "https://m.gutenberg.org/ebooks.opds/",
        needs_login = false,
    },
    {
        id = "standardebooks",
        title = "Standard Ebooks",
        description = _("Free classics, carefully corrected and nicely laid out."),
        url = "https://standardebooks.org/feeds/opds",
        -- Standard Ebooks may ask for a Patrons Circle login before it serves this
        -- feed (their website explains how members sign in to feeds). Without one the
        -- catalog can answer "not authorised"; the reader can add their login by
        -- editing the catalog in the OPDS list.
        needs_login = true,
        login_note = _("This catalog may ask for a Standard Ebooks Patrons Circle login."),
    },
    -- Libraries in other languages. Each answered with a catalog when checked on 2026-11-28.
    {
        id = "wolnelektury",
        title = "Wolne Lektury",
        description = _("Free books in Polish: school reading and classics."),
        url = "https://wolnelektury.pl/opds/",
        needs_login = false,
    },
    {
        id = "textos",
        title = "textos.info",
        description = _("Free books in Spanish."),
        url = "https://www.textos.info/catalogo.atom",
        needs_login = false,
    },
    {
        id = "ebooksgratuits",
        title = "Ebooks libres et gratuits",
        description = _("Free books in French."),
        url = "https://www.ebooksgratuits.com/opds/",
        needs_login = false,
    },
}

--- A copy of the presets, for showing in the Store:
-- { { id, title, description, url, needs_login, login_note }, … }
function Opds.catalogs()
    local list = {}
    for __, preset in ipairs(Opds.presets) do
        local copy = {}
        for k, v in pairs(preset) do copy[k] = v end
        table.insert(list, copy)
    end
    return list
end

--- The stock settings file of the `opds` plugin.
function Opds.settingsFile()
    return DataStorage:getSettingsDir() .. "/opds.lua"
end

-- Two addresses are the same catalog when they differ only by scheme, a "www." or
-- "m." prefix, upper/lower case, a query string or a trailing slash.
local function normalize(url)
    if type(url) ~= "string" then return "" end
    url = url:lower():gsub("^%a[%w+.-]*://", ""):gsub("[?#].*$", "")
    url = url:gsub("^www%.", ""):gsub("^m%.", ""):gsub("/+$", "")
    return url
end
Opds.normalizeUrl = normalize

local function findServer(servers, url)
    local wanted = normalize(url)
    for i, server in ipairs(servers) do
        if type(server) == "table" and normalize(server.url) == wanted then
            return server, i
        end
    end
end

--- Adds the presets that are missing from the reader's OPDS catalog list.
--
-- Safe to call at every start: it never removes or changes an entry, never adds a
-- catalog that is already there (under any title), and never brings back a preset the
-- reader has deleted.
--
-- With the `opds` plugin loaded (`ui.opds`), the plugin's own live list is changed and
-- saved. Without it, the settings file is changed directly; if that file has no list
-- yet, nothing is written (the plugin fills in its defaults on its first run, and the
-- next call tops them up), and the result says `deferred = true`.
--
-- @param ui the running FileManager or ReaderUI (may be nil)
-- @param opts optional, for tests: { settings_file = "/path/opds.lua" } forces the
--   file to be used directly
-- @treturn table { added = { preset ids added by this call }, deferred = bool }
function Opds.ensurePresets(ui, opts)
    opts = opts or {}
    local plugin = not opts.settings_file and ui and ui.opds or nil
    local settings, servers
    if plugin and plugin.loadSettings then
        plugin:loadSettings()
        settings, servers = plugin.settings, plugin.servers
    else
        plugin = nil
        settings = LuaSettings:open(opts.settings_file or Opds.settingsFile())
        servers = settings:readSetting("servers")
    end
    if type(settings) ~= "table" or type(servers) ~= "table" then
        return { added = {}, deferred = true }
    end

    local seen = settings:readSetting(SEEN_KEY)
    if type(seen) ~= "table" then seen = {} end
    local added, changed = {}, false
    for __, preset in ipairs(Opds.presets) do
        if not seen[preset.id] then
            if not findServer(servers, preset.url) then
                table.insert(servers, { title = preset.title, url = preset.url })
                table.insert(added, preset.id)
            end
            seen[preset.id] = true
            changed = true
        end
    end
    if changed then
        settings:saveSetting(SEEN_KEY, seen)
        settings:saveSetting("servers", servers)
        -- Save now, so the list and the memory of what was offered can't drift apart.
        settings:flush()
    end
    return { added = added, deferred = false }
end

--- Opens KOReader's OPDS browser at `preset` (an entry of `Opds.catalogs()`).
--
-- Uses the reader's own entry for that catalog when there is one (so a saved login
-- and download folder apply); otherwise opens the address directly. Going back from
-- the catalog's first page shows the reader's list of catalogs; closing it returns to
-- wherever this was called from. The OPDS browser asks to connect to Wi-Fi itself.
--
-- @treturn bool true when the browser was opened
-- @treturn string when false: one sentence saying why
function Opds.open(ui, preset)
    local plugin = ui and ui.opds
    if type(preset) ~= "table" or type(preset.url) ~= "string" then
        return false, _("That catalog couldn't be found.")
    end
    if not plugin or not plugin.onShowOPDSCatalog then
        return false, _("Free catalogs need the OPDS feature, which is turned off. Turn it on in the plugin settings and restart.")
    end
    plugin:onShowOPDSCatalog()
    local browser = plugin.opds_browser
    if not browser or not browser.onMenuSelect then
        return false, _("The catalog couldn't be opened. Please try again.")
    end
    local item
    local wanted = normalize(preset.url)
    -- The first row of the browser's list is "Downloads", not a catalog.
    for i = 2, #(browser.item_table or {}) do
        local row = browser.item_table[i]
        if type(row) == "table" and normalize(row.url) == wanted then
            row.idx = row.idx or i
            item = row
            break
        end
    end
    item = item or { text = preset.title, url = preset.url }
    -- Back from this catalog's first page returns to khome's Store, not to the list
    -- of catalogs (a khome hook in OPDSBrowser:onReturn reads this).
    browser.khome_single_catalog = true
    browser:onMenuSelect(item)
    return true
end

return Opds
