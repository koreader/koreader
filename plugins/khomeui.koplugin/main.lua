--[[
khomeui: khome's interface, shown instead of KOReader's file browser.

  khomekit.lua          the UI kit every khome screen is built from
  khomeui_shell.lua     status bar, tabs, bottom bar, page stack
  khomeui_quick.lua     quick settings
  khomeui_books.lua     the books on the device (finding, sorting, grouping)
  khomeui_home.lua      Home tab
  khomeui_library.lua   Library tab
  khomeui_store.lua, khomeui_apps.lua, khomeui_settings.lua   the other three tabs

How it fits into KOReader: whenever the file browser starts, the shell is shown on
top of it (the file browser stays underneath, unseen and untouched). Opening a book
closes the file browser, and the shell with it; closing the book brings the file
browser back, and the shell with it, on the tab it was on.

Settings:  khome_ui_enabled (default: on in a khome session and in the emulator)
           khome_ui_scale, khome_library_view / _sort / _filter / _group
Events:    KhomeHome             leave the book (if in one) and show Home
           KhomeShowTab(id)      the same, for any tab
           KhomeLibraryChanged   books were added: look through the library again
Other plugins reach the shell as ui.khomeui.shell, and the kit with require("khomekit").
--]]

local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

-- A plugin's folder is only on package.path while it loads: require our own
-- modules here, not later.
local Kit = require("khomekit")
local Books = require("khomeui_books")
local Shell = require("khomeui_shell")
local FirstRun = require("khomeui_firstrun")
-- Each of these registers its tab with the shell.
require("khomeui_home")
require("khomeui_library")
require("khomeui_store")
require("khomeui_apps")
require("khomeui_settings")

local KhomeUI = WidgetContainer:extend{
    name = "khomeui",
    is_doc_only = false,
}

--- Is khome's interface the way around? (Otherwise KOReader's file browser is.)
function KhomeUI.isEnabled()
    local setting = G_reader_settings:readSetting("khome_ui_enabled")
    if setting ~= nil then return setting == true end
    return os.getenv("KHOME") == "1" or Device:isEmulator() or (Device.isSDL and Device:isSDL()) or false
end

function KhomeUI:init()
    -- The time zone chosen at the first start (nothing else tells the clock where we are).
    FirstRun.applyZone()
    self.shell = Shell
    self.kit = Kit
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    if self:inFileBrowser() and KhomeUI.isEnabled() and not Shell.stock_mode then
        -- The file browser is put on screen right after its plugins are made: get in
        -- front of it before anything is painted. (onShow below is the usual way in;
        -- this is the safety net.)
        UIManager:nextTick(function() self:showShell() end)
    end
end

function KhomeUI:inFileBrowser()
    return self.ui ~= nil and self.ui.document == nil
end

function KhomeUI:showShell()
    if not self:inFileBrowser() then return end
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance ~= self.ui then return end -- that file browser has gone
    Shell:show(self.ui)
    -- The very first time: language, Wi-Fi, time zone, text size and a short tour.
    FirstRun.maybeStart(Shell)
end

-- The file browser was just put on screen.
function KhomeUI:onShow()
    if self:inFileBrowser() and KhomeUI.isEnabled() and not Shell.stock_mode then
        self:showShell()
    end
end

-- The file browser is closing (a book is opening, or KOReader is quitting).
function KhomeUI:onCloseWidget()
    if self:inFileBrowser() and Shell.ui == self.ui then
        Shell:hide()
    end
end

function KhomeUI:onDispatcherRegisterActions()
    Dispatcher:registerAction("khome_home", {
        category = "none", event = "KhomeHome", title = _("Home"), general = true,
    })
end

function KhomeUI:addToMainMenu(menu_items)
    menu_items.khome_home = {
        text = _("Home"),
        sorting_hint = "main",
        callback = function()
            UIManager:nextTick(function()
                UIManager:broadcastEvent(Event:new("KhomeHome"))
            end)
        end,
    }
end

--- Show a tab, leaving the book first if one is open.
function KhomeUI:goToTab(id)
    if not Shell.tabs[id] then return end
    Shell.stock_mode = false
    if self:inFileBrowser() then
        if Shell.shown then
            Shell:showTab(id)
        else
            Shell:showTab(id) -- remembered; shown below
            self:showShell()
        end
        return
    end
    -- In a book: remember where to land, then close it. KOReader starts the file
    -- browser again, and the shell comes up over it.
    Shell:showTab(id)
    local ui = self.ui
    UIManager:nextTick(function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance == ui then ui:onHome() end
    end)
end

function KhomeUI:onKhomeHome()
    self:goToTab("home")
    return true
end

function KhomeUI:onKhomeShowTab(id)
    self:goToTab(id)
    return true
end

-- A book arrived (Wi-Fi transfer, the store).
-- The clock was set from the internet: show the new time.
function KhomeUI:onKhomeTimeChanged()
    if Shell.shown then Shell:updateStatus() end
end

function KhomeUI:onKhomeLibraryChanged()
    Books.Library:markStale()
    if Shell.shown then Books.Library:ensure() end
end

return KhomeUI
