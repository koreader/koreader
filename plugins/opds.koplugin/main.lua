local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local LuaSettings = require("luasettings")
local OPDSBrowser = require("opdsbrowser")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local OPDS = WidgetContainer:extend{
    name = "opds",
    settings_file = DataStorage:getSettingsDir() .. "/opds.lua",
    settings = nil,
    opds_settings = nil,
    servers = nil,
    downloads = nil,
    pending_syncs = nil,
    updated = nil,
    default_servers = {
        {
            title = "Project Gutenberg",
            url = "https://gutenberg.org/ebooks.opds/",
        },
        {
            title = "Standard Ebooks",
            url = "https://standardebooks.org/feeds/opds",
        },
        {
            title = "ManyBooks",
            url = "http://manybooks.net/opds/index.php",
        },
        {
            title = "Internet Archive",
            url = "https://bookserver.archive.org/",
        },
        {
            title = "Fireside Folio",
            url = "https://firesidefolio.com/opds/catalog/v2",
        },
        {
            title = "textos.info (Spanish)",
            url = "https://www.textos.info/catalogo.atom",
        },
        {
            title = "Gallica (French)",
            url = "https://gallica.bnf.fr/opds",
        },
        {
            title = "ebooksgratuits.com (French)",
            url = "https://www.ebooksgratuits.com/opds/index.php",
        },
        {
            title = "Wolne Lektury (Polish)",
            url = "https://wolnelektury.pl/opds/",
        },
    },
}

function OPDS:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function OPDS:loadSettings()
    if self.settings then return end
    self.settings = LuaSettings:open(self.settings_file)
    if next(self.settings.data) == nil then
        self.updated = true -- first run, force flush
    end
    self.opds_settings = self.settings:readSetting("settings", {})
    self.servers = self.settings:readSetting("servers", self.default_servers)
    self.downloads = self.settings:readSetting("downloads", {})
    self.pending_syncs = self.settings:readSetting("pending_syncs", {})
end

function OPDS:onDispatcherRegisterActions()
    Dispatcher:registerAction("opds_show_catalog",
        {category="none", event="ShowOPDSCatalog", title=_("OPDS Catalog"), filemanager=true,})
    Dispatcher:registerAction("opds_sync_all_catalogs",
        {category="none", event="SyncAllOPDSCatalogs", arg=false, title=_("Sync all OPDS catalogs"), filemanager=true,})
    Dispatcher:registerAction("opds_force_sync_all_catalogs",
        {category="none", event="SyncAllOPDSCatalogs", arg=true, title=_("Force sync all OPDS catalogs"), filemanager=true,})
end

function OPDS:addToMainMenu(menu_items)
    if not self.ui.document then -- FileManager menu only
        menu_items.opds = {
            text = _("OPDS catalog"),
            callback = function()
                self:onShowOPDSCatalog()
            end,
        }
        menu_items.calibre_web = {
            text = _("Calibre-Web"),
            callback = function()
                self:onShowCalibreWeb()
            end,
        }
    end
end

-- Calibre-Web keeps its own settings, mappings and caches, separate from OPDS catalogs
function OPDS:getCalibreWebStore()
    if not self.calibre_web_store then
        local CalibreWebIndex = require("calibrewebindex")
        self.calibre_web_store = CalibreWebIndex.Store:new(DataStorage:getSettingsDir())
    end
    return self.calibre_web_store
end

function OPDS:onShowCalibreWeb()
    local CalibreWebBrowser = require("calibrewebbrowser")
    -- Survives closing the view (never persisted): session password, server client, partial results
    self.calibre_web_session = self.calibre_web_session or {}
    self.calibre_web_browser = CalibreWebBrowser:new{
        store = self:getCalibreWebStore(),
        session = self.calibre_web_session,
        is_popout = false,
        is_borderless = true,
        title_bar_fm_style = true,
        _manager = self,
        close_callback = function()
            UIManager:close(self.calibre_web_browser)
            self.calibre_web_browser = nil
        end,
    }
    UIManager:show(self.calibre_web_browser)
end

function OPDS:openCalibreWebFile(file)
    if self.calibre_web_browser then
        self.calibre_web_browser.close_callback()
    end
    if self.ui.document then
        self.ui:switchDocument(file)
    else
        self.ui:openFile(file)
    end
end

function OPDS:setupOPDSBrowser()
    self:loadSettings()
    self.opds_browser = OPDSBrowser:new{
        settings = self.opds_settings,
        servers = self.servers,
        downloads = self.downloads,
        pending_syncs = self.pending_syncs,
        title = _("OPDS catalog"),
        is_popout = false,
        is_borderless = true,
        title_bar_fm_style = true,
        _manager = self,
        file_downloaded_callback = function(file)
            self:showFileDownloadedDialog(file)
        end,
        file_read_now_callback = function(file)
            self:openDownloadedFile(file)
        end,
        close_callback = function()
            if self.opds_browser.download_list then
                self.opds_browser.download_list.close_callback()
            end
            UIManager:close(self.opds_browser)
            self.opds_browser = nil
            if self.last_downloaded_file then
                if self.ui.file_chooser then
                    local pathname = util.splitFilePathName(self.last_downloaded_file)
                    self.ui.file_chooser:changeToPath(pathname, self.last_downloaded_file)
                end
                self.last_downloaded_file = nil
            end
        end,
    }
end

function OPDS:onShowOPDSCatalog()
    self:setupOPDSBrowser()
    UIManager:show(self.opds_browser)
    return true
end

function OPDS:onSyncAllOPDSCatalogs(is_force)
    self:setupOPDSBrowser()
    self.opds_browser.sync_force = is_force
    self.opds_browser:checkSyncDownload()
    return true
end

function OPDS:showFileDownloadedDialog(file)
    self.last_downloaded_file = file
    local confirm_box = ConfirmBox:new{
        text = T(_("File saved to:\n%1\nWould you like to read the downloaded book now?"), BD.filepath(file)),
        ok_text = _("Read now"),
        ok_callback = function()
            self:openDownloadedFile(file)
        end,
    }
    -- As the InfoMessage "Downloading" is getting closed, show this ConfirmBox on the next UI tick to avoid e-Ink rendering congestion
    UIManager:nextTick(function()
        UIManager:show(confirm_box)
    end)
end

-- Closes the browser and opens the book, either freshly downloaded or already on disk
function OPDS:openDownloadedFile(file)
    -- No need to have close_callback() navigate the file browser to the file, we're opening it
    self.last_downloaded_file = nil
    self.opds_browser.close_callback()
    if self.ui.document then
        self.ui:switchDocument(file)
    else
        self.ui:openFile(file)
    end
end

function OPDS:onFlushSettings()
    if self.updated then
        self.settings:flush()
        self.updated = nil
    end
    if self.calibre_web_store then
        self.calibre_web_store:flush()
    end
end

return OPDS
