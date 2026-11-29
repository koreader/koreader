--[[
khome: a "Kindle" menu inside khome, so you rarely need the Kindle UI.

  Gear tab > Kindle
    Wi-Fi             on/off, choose a network, network info
    Kindle info       model, serial number, firmware, battery, storage, network, memory
    Apps (KPM)        browse, install, update, open and remove KPM packages
    Terminal          a shell inside khome
    khome     start at boot, log, version check, khome update
    Power             sleep, restart, power off, exit to the Kindle UI
--]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local KeyValuePage = require("ui/widget/keyvaluepage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local C = require("khome_common")
local KPM = require("khome_kpm")
local Updates = require("khome_updates")
local Version = require("khome_version")

local P = C.paths

local khome = WidgetContainer:extend{
    name = "khome",
    is_doc_only = false,
}

function khome:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function khome:onDispatcherRegisterActions()
    Dispatcher:registerAction("khome_info", {
        category = "none", event = "khomeShowInfo", title = _("Kindle info"), device = true,
    })
    Dispatcher:registerAction("khome_wifi_networks", {
        category = "none", event = "khomeWifiNetworks", title = _("Choose Wi-Fi network"), device = true,
    })
    Dispatcher:registerAction("khome_panel", {
        category = "none", event = "khomeShowPanel", title = _("Kindle quick panel"), device = true,
    })
    Dispatcher:registerAction("khome_wifi_transfer", {
        category = "none", event = "khomeWifiTransfer", title = _("Send books over Wi-Fi"), device = true,
    })
end

function khome:onkhomeWifiTransfer()
    self:showWifiTransfer()
    return true
end

-- "Send books to this Kindle": a page served from the device, opened by scanning a code.
function khome:showWifiTransfer()
    if self.transfer_screen and not self.transfer_screen.closed then return end
    -- Loaded on first use: it pulls in the server and its page.
    local TransferScreen = require("khome_transfer_screen")
    self.transfer_screen = TransferScreen:new{}
    UIManager:show(self.transfer_screen)
end

-- A book arrived (Wi-Fi transfer, the store): let the stock file browser show it.
function khome:onKhomeLibraryChanged()
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        FileManager.instance:onRefresh()
    end
end

function khome:onkhomeShowPanel()
    self:showPanel()
    return true
end

-- A one-screen panel for gestures and home-screen shortcuts.
function khome:showPanel()
    local dialog
    local function act(fn)
        return function()
            UIManager:close(dialog)
            fn()
        end
    end
    local wifi_on = NetworkMgr:isWifiOn()
    local buttons = {
        {
            {
                text = wifi_on and _("Wi-Fi off") or _("Wi-Fi on"),
                enabled = Device:hasWifiToggle(),
                callback = act(function()
                    if wifi_on then NetworkMgr:toggleWifiOff(nil, true) else NetworkMgr:toggleWifiOn(nil, false, true) end
                end),
            },
            { text = _("Choose network"), enabled = Device:hasWifiToggle(), callback = act(function() self:chooseNetwork() end) },
        },
        {
            { text = _("Kindle info"), callback = act(function() self:showInfo() end) },
            {
                text = _("Terminal"),
                enabled = self.ui.inkterm ~= nil,
                callback = act(function() self.ui:handleEvent(Event:new("InkTermOpen")) end),
            },
        },
        {
            { text = _("Restart"), enabled = Device:canReboot(), callback = act(function() UIManager:askForReboot() end) },
            { text = _("Power off"), enabled = Device:canPowerOff(), callback = act(function() UIManager:askForPowerOff() end) },
        },
        {
            { text = _("Exit to the Kindle UI"), callback = act(function() self:exitToKindleUI() end) },
        },
    }
    dialog = ButtonDialog:new{ title = _("Kindle"), buttons = buttons }
    UIManager:show(dialog)
end

function khome:onkhomeShowInfo()
    self:showInfo()
    return true
end

function khome:onkhomeWifiNetworks()
    self:chooseNetwork()
    return true
end

-- --------------------------------------------------------------------------
-- Kindle info

local function prettyModel(model)
    if not model then return nil end
    local s = model:gsub("PaperWhite", "Paperwhite"):gsub("ColorSoft", "Colorsoft")
    s = s:gsub("(%l)(%u)", "%1 %2"):gsub("(%a)(%d)", "%1 %2")
    return s
end

local function firmware()
    local line = C.readFirstLine(P.prettyversion)
    return line and (line:gsub("^Kindle%s+", "")) or nil
end

local function ipAddress()
    local out = C.popen("ifconfig wlan0")
    local ip = out:match("inet addr:(%d+%.%d+%.%d+%.%d+)") or out:match("inet (%d+%.%d+%.%d+%.%d+)")
    if not ip then
        ip = C.popen("ip -4 addr show wlan0"):match("inet (%d+%.%d+%.%d+%.%d+)")
    end
    return ip
end

local function uptime()
    local secs = tonumber((C.readFirstLine("/proc/uptime") or ""):match("^(%d+)"))
    if not secs then return nil end
    local d, h, m = math.floor(secs / 86400), math.floor(secs % 86400 / 3600), math.floor(secs % 3600 / 60)
    if d > 0 then return T(_("%1 d %2 h %3 min"), d, h, m) end
    return T(_("%1 h %2 min"), h, m)
end

local function memory()
    local info = C.readAll("/proc/meminfo") or ""
    local total = tonumber(info:match("MemTotal:%s+(%d+)"))
    local avail = tonumber(info:match("MemAvailable:%s+(%d+)") or info:match("MemFree:%s+(%d+)"))
    if not total or not avail then return nil end
    return T(_("%1 free of %2"), util.getFriendlySize(avail * 1024), util.getFriendlySize(total * 1024))
end

function khome:autostartState()
    if not C.exists(P.conf) then return _("not installed") end
    if C.exists(P.kill_switch) then return _("off") end
    return _("on")
end

function khome:showInfo()
    local kv = {}
    local function put(k, v) table.insert(kv, { k, v or "—" }) end
    local function sep() if #kv > 0 then kv[#kv].separator = true end end

    put(_("Model"), prettyModel(Device.model))
    put(_("Serial number"), C.readFirstLine(P.usid))
    put(_("Firmware"), firmware())
    put(_("khome version"), Version.pretty(Version.current()))
    put(_("Reading engine"), T(_("KOReader %1"), Version.engine()))
    sep()

    local powerd = Device:getPowerDevice()
    local ok_cap, cap = pcall(powerd.getCapacity, powerd)
    local ok_chg, charging = pcall(powerd.isCharging, powerd)
    if ok_cap and cap then
        put(_("Battery"), tostring(cap) .. "%" .. ((ok_chg and charging) and (" " .. _("(charging)")) or ""))
    end
    local du = util.diskUsage(P.us)
    if du and du.available and du.total then
        put(_("Storage"), T(_("%1 free of %2"), util.getFriendlySize(du.available), util.getFriendlySize(du.total)))
    end
    put(_("Memory"), memory())
    put(_("Uptime"), uptime())
    sep()

    local wifi_on = NetworkMgr:isWifiOn()
    put(_("Wi-Fi"), wifi_on and (NetworkMgr:isConnected() and _("connected") or _("on, not connected")) or _("off"))
    if wifi_on then
        local ok_nw, nw = pcall(NetworkMgr.getCurrentNetwork, NetworkMgr)
        put(_("Network"), ok_nw and nw and nw.ssid or nil)
        put(_("IP address"), ipAddress())
    end
    put(_("MAC address"), C.readFirstLine("/sys/class/net/wlan0/address"))
    sep()

    put(_("khome at boot"), self:autostartState())
    put(_("Running in place of the Kindle UI"), C.iskhomeSession() and _("yes") or _("no"))

    UIManager:show(KeyValuePage:new{
        title = _("Kindle info"),
        kv_pairs = kv,
    })
end

-- --------------------------------------------------------------------------
-- Wi-Fi

function khome:chooseNetwork()
    if not Device:hasWifiToggle() then return end
    if NetworkMgr:isWifiOn() then
        NetworkMgr.wifi_toggle_long_press = true -- ask for the list even when connected
        NetworkMgr:reconnectOrShowNetworkMenu(nil, true)
    else
        NetworkMgr:toggleWifiOn(nil, true, true)
    end
end

function khome:wifiMenu()
    local items = {}
    if Device:hasWifiToggle() then
        table.insert(items, NetworkMgr:getWifiToggleMenuTable())
        table.insert(items, {
            text = _("Choose network…"),
            keep_menu_open = true,
            callback = function() self:chooseNetwork() end,
        })
    end
    table.insert(items, NetworkMgr:getInfoMenuTable())
    items[#items].separator = true
    table.insert(items, {
        text = _("Adding a network"),
        keep_menu_open = true,
        callback = function()
            UIManager:show(InfoMessage:new{
                text = _("Choose network… lists the networks around you. khome can join networks the Kindle already knows, or ask for a password for a new one."),
            })
        end,
    })
    return { text = _("Wi-Fi"), sub_item_table = items }
end

-- --------------------------------------------------------------------------
-- Exiting / handing off to the Kindle UI

function khome:exitToKindleUI()
    self.ui:handleEvent(Event:new("Exit"))
end

-- Open a KPM app that needs the Kindle UI. Under khome the supervisor
-- opens it once the Kindle UI is back, then returns to khome when it closes.
function khome:openApp(pkg)
    if not C.isSafeId(pkg.id) then return end
    local session = C.iskhomeSession()
    UIManager:show(ConfirmBox:new{
        text = session
            and T(_("%1 runs in the Kindle UI.\n\nkhome will close, %1 will open in about 20 seconds, and khome comes back when you close %1."), pkg.name)
            or T(_("%1 runs in the Kindle UI.\n\nkhome will close and %1 will open."), pkg.name),
        ok_text = _("Open"),
        ok_callback = function()
            if session then
                C.writeFile(P.handoff, pkg.id .. "\n")
            else
                os.execute(string.format("(sleep 3; %s) >/dev/null 2>&1 &", KPM.command("launch", pkg.id)))
            end
            self:exitToKindleUI()
        end,
    })
end

-- --------------------------------------------------------------------------
-- Apps (KPM)

function khome:afterJob(title, code, output)
    local status = code == 0 and _("Done.") or T(_("Failed (exit code %1)."), code)
    C.showText(title, status .. "\n\n" .. output)
end

function khome:runKpm(title, ...)
    local cmd = KPM.command("-y", ...)
    C.runJob(title .. "\n\n" .. _("Working… this can take a minute."), cmd, function(code, output)
        self:afterJob(title, code, output)
    end)
end

function khome:installPackage(pkg, verb)
    self:runKpm(T(_("%1 %2"), verb, pkg.name), "install", pkg.id)
end

function khome:uninstallPackage(pkg)
    UIManager:show(ConfirmBox:new{
        text = T(_("Remove %1?"), pkg.name),
        ok_text = _("Remove"),
        ok_callback = function()
            self:runKpm(T(_("Removing %1"), pkg.name), "uninstall", pkg.id)
        end,
    })
end

function khome:updateAllApps()
    local list = KPM.list()
    local ids = {}
    for _i, pkg in ipairs(list or {}) do
        if pkg.upgradable and not pkg.protected and C.isSafeId(pkg.id) then
            table.insert(ids, pkg.id)
        end
    end
    if #ids == 0 then
        UIManager:show(InfoMessage:new{ text = _("All apps are up to date. (Tip: refresh the package list first.)") })
        return
    end
    self:runKpm(T(_("Updating %1 app(s)"), #ids), "install", unpack(ids))
end

function khome:packageItems(pkg)
    local items = {
        {
            text = _("About"),
            keep_menu_open = true,
            callback = function()
                C.showText(pkg.name, table.concat({
                    pkg.description or "",
                    "",
                    T(_("Author: %1"), pkg.author or "?"),
                    T(_("Package: %1 (%2)"), pkg.id, pkg.repository or _("installed locally")),
                    T(_("Installed: %1"), pkg.installed or _("no")),
                    T(_("Latest: %1"), pkg.latest or "?"),
                }, "\n"))
            end,
        },
    }
    if pkg.protected then
        table.insert(items, {
            text = _("Managed by khome updates"),
            enabled = false,
        })
        return items
    end
    if not pkg.installed then
        table.insert(items, {
            text = T(_("Install %1"), pkg.latest or ""),
            enabled = pkg.latest ~= nil,
            callback = function() self:installPackage(pkg, _("Installing")) end,
        })
    else
        table.insert(items, {
            text = pkg.upgradable and T(_("Update to %1"), pkg.latest) or _("Up to date"),
            enabled = pkg.upgradable,
            callback = function() self:installPackage(pkg, _("Updating")) end,
        })
        table.insert(items, {
            text = _("Open"),
            enabled = pkg.launchable,
            callback = function() self:openApp(pkg) end,
        })
        table.insert(items, {
            text = _("Remove"),
            callback = function() self:uninstallPackage(pkg) end,
        })
    end
    return items
end

function khome:appsItems()
    local items = {}
    if not KPM.isInstalled() then
        table.insert(items, {
            text = _("KPM isn't installed on this Kindle"),
            keep_menu_open = true,
            callback = function()
                UIManager:show(InfoMessage:new{
                    text = _("KPM comes with recent jailbreaks (the KindleModding hotfix). Older jailbreaks don't have it."),
                })
            end,
        })
        return items
    end
    table.insert(items, {
        text = _("Refresh package list"),
        callback = function() self:runKpm(_("Refreshing the package list"), "update") end,
    })
    table.insert(items, {
        text = _("Update all apps"),
        callback = function() self:updateAllApps() end,
        separator = true,
    })
    local list, err = KPM.list()
    if not list then
        table.insert(items, { text = err, enabled = false })
        return items
    end
    if #list == 0 then
        table.insert(items, { text = _("No packages yet. Refresh the package list."), enabled = false })
    end
    for _i, pkg in ipairs(list) do
        local state
        if pkg.upgradable then
            state = T(_("update: %1"), pkg.latest)
        elseif pkg.installed then
            state = T(_("installed %1"), pkg.installed)
        else
            state = pkg.latest or ""
        end
        table.insert(items, {
            text = pkg.name .. "  ·  " .. state,
            sub_item_table_func = function() return self:packageItems(pkg) end,
        })
    end
    return items
end

-- --------------------------------------------------------------------------
-- Terminal

function khome:terminalItems()
    return {
        {
            text = _("Terminal"),
            enabled_func = function() return self.ui.inkterm ~= nil end,
            callback = function()
                UIManager:nextTick(function() self.ui:handleEvent(Event:new("InkTermOpen")) end)
            end,
            help_text = _("A command line that runs inside khome."),
        },
    }
end

-- --------------------------------------------------------------------------
-- khome settings

function khome:homeItems()
    return {
        {
            text = _("Start khome at boot"),
            enabled_func = function() return C.exists(P.conf) end,
            checked_func = function() return C.exists(P.conf) and not C.exists(P.kill_switch) end,
            callback = function()
                if C.exists(P.kill_switch) then
                    os.execute("rm -rf " .. C.shellQuote(P.kill_switch))
                    os.remove(P.fails)
                else
                    C.writeFile(P.kill_switch, "")
                end
            end,
            help_text = _("Turns the switch to khome at boot on or off. (Same as creating or deleting the KHOME_OFF folder.) To install or remove the boot job itself, use the khome scriptlets in the Kindle UI."),
        },
        {
            text = _("Check versions"),
            keep_menu_open = true,
            enabled_func = function() return C.exists(P.khomeupdate) end,
            callback = function()
                C.runJob(_("Checking versions…"), "/bin/sh " .. C.shellQuote(P.khomeupdate) .. " check",
                    function(_code, output) C.showText(_("Versions"), output) end)
            end,
        },
        {
            text_func = function()
                return Updates.available() and _("Updates (one is ready)") or _("Updates")
            end,
            keep_menu_open = true,
            callback = function() self:showUpdates() end,
            help_text = _("Checks for a newer khome and installs it. Your books and settings stay."),
        },
        {
            text = _("Open Recovery"),
            enabled_func = function() return C.iskhomeSession() and Device.khomeRequest ~= nil end,
            callback = function()
                UIManager:show(ConfirmBox:new{
                    text = _("Close khome and open Recovery?\n\nRecovery can start khome without add-ons, connect to a computer, or bring back the Kindle's own screen."),
                    ok_text = _("Open Recovery"),
                    ok_callback = function()
                        if Device:khomeRequest("recovery") then
                            self.ui:handleEvent(Event:new("Exit"))
                        end
                    end,
                })
            end,
        },
        {
            text = _("View log"),
            keep_menu_open = true,
            callback = function()
                local log = C.readAll(P.log) or ""
                local lines = {}
                for line in log:gmatch("[^\n]+") do table.insert(lines, line) end
                local first = math.max(1, #lines - 200)
                C.showText(_("khome log"), table.concat(lines, "\n", first, #lines))
            end,
        },
    }
end

-- Check for a newer khome and offer to install it.
function khome:showUpdates()
    local info_msg = InfoMessage:new{ text = _("Checking for updates…") }
    UIManager:show(info_msg)
    Updates.check(function(info)
        UIManager:close(info_msg)
        if info.state == "update" or info.state == "missing" or info.state == "wrongbuild" then
            local text = info.summary
            if info.notes then
                text = text .. "\n\n" .. _("What's new:") .. "\n" .. info.notes
            end
            UIManager:show(ConfirmBox:new{
                text = text,
                ok_text = _("Install"),
                cancel_text = _("Later"),
                ok_callback = function() Updates.install(self.ui, info) end,
            })
        else
            UIManager:show(InfoMessage:new{
                text = info.summary .. "\n\n" .. Version.display(),
            })
        end
    end)
end

-- Unplugged from a computer on a Kindle that serves files while khome runs (MTP):
-- books may have been copied on, so let the library look again.
function khome:onNotCharging()
    if os.getenv("KHOME_USB") == "mtp" then
        UIManager:nextTick(function()
            UIManager:broadcastEvent(Event:new("KhomeLibraryChanged"))
        end)
    end
end

-- Wi-Fi came up: look for a newer khome, quietly, at most once a day.
function khome:onNetworkConnected()
    Updates.backgroundCheck()
end

-- --------------------------------------------------------------------------
-- Power

function khome:powerItems()
    return {
        {
            text = _("Sleep"),
            enabled_func = function() return Device:canSuspend() end,
            callback = function() UIManager:suspend() end,
        },
        {
            text = _("Restart the Kindle"),
            enabled_func = function() return Device:canReboot() end,
            callback = function() UIManager:askForReboot() end,
        },
        {
            text = _("Power off"),
            enabled_func = function() return Device:canPowerOff() end,
            callback = function() UIManager:askForPowerOff() end,
            separator = true,
        },
        {
            text = _("Exit to the Kindle UI"),
            callback = function()
                UIManager:show(ConfirmBox:new{
                    text = _("Close khome and go to the Kindle UI?"),
                    ok_text = _("Exit"),
                    ok_callback = function() self:exitToKindleUI() end,
                })
            end,
        },
    }
end

-- --------------------------------------------------------------------------

function khome:addToMainMenu(menu_items)
    menu_items.khome_kindle = {
        text = _("Kindle"),
        sorting_hint = "setting",
        sub_item_table = {
            self:wifiMenu(),
            {
                text = _("Kindle info"),
                keep_menu_open = true,
                callback = function() self:showInfo() end,
                separator = true,
            },
            {
                text = _("Apps (KPM)"),
                sub_item_table_func = function() return self:appsItems() end,
            },
            {
                text = _("Terminal"),
                sub_item_table_func = function() return self:terminalItems() end,
                separator = true,
            },
            {
                text = _("khome"),
                sub_item_table_func = function() return self:homeItems() end,
            },
            {
                text = _("Power"),
                sub_item_table_func = function() return self:powerItems() end,
            },
            {
                text = _("Send books over Wi-Fi"),
                help_text = _("Shows a code to scan with your phone, or an address to type on a computer, to send books to this Kindle without a cable."),
                callback = function() self:showWifiTransfer() end,
            },
        },
    }
end

logger.dbg("khome: plugin loaded")

return khome
