--[[--
Store: books without copy protection, and free catalogs.

This plugin is the Store's engine room. It has no screens of its own yet: it offers
`self.store` (see `khomestore_store` for everything it can do) and the interface
plugin (khomeui) builds the Store screens on top of it:

    local store = ui.khomestore and ui.khomestore.store
    store:sections(function(sections, err) … end)

Pieces:
    khomestore_store      the facade the UI uses
    khomestore_provider   the provider interface and the book record
    khomestore_filter     the DRM-free gate (nothing protected gets past it)
    khomestore_curated    hand-checked picks (the provider from day one)
    khomestore_mock       a pretend shop for development (KHOME_STORE_MOCK=1) and tests
    khomestore_ebookscom  placeholder, not connected
    khomestore_opds       free catalogs (Project Gutenberg, Standard Ebooks)
    khomestore_secrets    the saved sign-in session (mode 600)
--]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Opds = require("khomestore_opds")
local Store = require("khomestore_store")

-- One store for the whole session: KOReader makes a new plugin object each time it
-- switches between the library and a book, and the sign-in and the remembered front
-- page should survive that.
local shared_store

local KhomeStore = WidgetContainer:extend{
    name = "khomestore",
    is_doc_only = false,
}

function KhomeStore:init()
    if not shared_store then
        shared_store = Store:new()
    end
    --- The facade. See khomestore_store.lua.
    self.store = shared_store
    -- UI entry points are added by khomeui
end

--- Adds the free catalogs to the OPDS catalog list. Safe to call at every start.
function KhomeStore:ensureOpdsPresets()
    return Opds.ensurePresets(self.ui)
end

--- Opens one of `self.store:opdsCatalogs()` in the OPDS browser.
-- @treturn bool true when opened; otherwise false and one sentence saying why
function KhomeStore:openOpdsCatalog(catalog)
    return Opds.open(self.ui, catalog)
end

--- Placeholder until khomeui provides the Store screens.
function KhomeStore:onKhomeStoreOpen()
    UIManager:show(InfoMessage:new{
        text = _("The Store isn't ready yet. It will arrive in a later update."),
    })
    return true
end

return KhomeStore
