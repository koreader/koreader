--[[
The Store tab: free books.

khome's store offers free sources only: public libraries of books that cost nothing
and carry no copy protection. Each one opens in the catalog browser, where a book is
found, downloaded and added to the library. Below them are the two other ways to get
books onto the device.

Nothing here talks to a shop, and nothing is bought.
--]]

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Kit = require("khomekit")
local Shell = require("khomeui_shell")

local Store = {}

-- The store plugin (khomestore) of the running app, or nil when it is turned off.
local function storePlugin(shell)
    local ui = shell and shell.ui
    return ui and ui.khomestore
end

--- The free catalogs to show: { { id, title, description, url, needs_login, login_note }, ... }
function Store.catalogs(shell)
    local plugin = storePlugin(shell)
    if not (plugin and plugin.store) then return {} end
    local ok, list = pcall(function() return plugin.store:opdsCatalogs() end)
    return ok and type(list) == "table" and list or {}
end

--- What a catalog's row says under its name.
function Store.describe(catalog)
    local text = catalog.description or ""
    if catalog.needs_login and catalog.login_note then
        text = text ~= "" and (text .. " " .. catalog.login_note) or catalog.login_note
    end
    return text
end

function Store.open(shell, catalog)
    local plugin = storePlugin(shell)
    if not plugin then
        Kit.error(_("The store is turned off."), _("Turn it on under Settings, Apps and tools, Add-ons."))
        return
    end
    local function go()
        local ok, why = plugin:openOpdsCatalog(catalog)
        if not ok then
            Kit.error(why or _("The catalog couldn't be opened."), _("Check Wi-Fi and try again."))
        end
    end
    local NetworkMgr = require("ui/network/manager")
    if NetworkMgr:isOnline() then
        go()
    else
        -- Asks to turn Wi-Fi on first where it can.
        NetworkMgr:runWhenOnline(go)
    end
end

function Store.rows(shell)
    local rows = {
        Kit.sectionHeader(_("Free books")),
        Kit.textRow(_("These libraries give books away. They are free to keep and have no copy protection. You need Wi-Fi.")),
    }
    local catalogs = Store.catalogs(shell)
    for _i, catalog in ipairs(catalogs) do
        table.insert(rows, Kit.row{
            title = catalog.title,
            subtitle = Store.describe(catalog),
            chevron = true,
            on_tap = function() Store.open(shell, catalog) end,
        })
    end
    if #catalogs == 0 then
        table.insert(rows, Kit.textRow(_("No libraries are set up. Turn the store on under Settings, Apps and tools, Add-ons.")))
    end
    table.insert(rows, Kit.sectionHeader(_("Books you already have")))
    table.insert(rows, Kit.row{
        title = _("Send books over Wi-Fi"),
        subtitle = _("Scan a code with your phone and pick the books to send."),
        chevron = true,
        on_tap = function() UIManager:broadcastEvent(Event:new("khomeWifiTransfer")) end,
    })
    table.insert(rows, Kit.row{
        title = _("Copy books from a computer"),
        subtitle = _("Plug in the cable and copy books into the documents folder."),
        chevron = true,
        on_tap = function()
            Kit.message(_("Plug this device into a computer with its cable, copy your books into the documents folder, then eject it on the computer. The books appear in your library."))
        end,
    })
    return rows
end

function Store.build(shell, width, height)
    -- The libraries are added to the catalog browser's own list once, here, because
    -- the store plugin loads before the catalog browser does.
    local plugin = storePlugin(shell)
    if plugin and not Store.presets_done then
        Store.presets_done = true
        pcall(function() plugin:ensureOpdsPresets() end)
    end
    return Kit.List:new{ width = width, height = height, rows = Store.rows(shell) }
end

Shell:registerTab{
    id = "store",
    title = _("Store"),
    icon = "store",
    order = 30,
    build = Store.build,
}

return Store
