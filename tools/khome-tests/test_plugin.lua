--[[
Tests the khome.koplugin against mocks of the KOReader APIs it uses
(signatures taken from KOReader v2026.07.1 sources). Run with system luajit:
  KHOME_* env vars point at a fake Kindle tree (see run_plugin_tests.sh).
Usage: luajit test_plugin.lua <plugin_dir> <expect_session 0|1>
--]]
local plugin_dir, expect_session = arg[1], arg[2] == "1"
package.path = plugin_dir .. "/?.lua;" .. package.path

local ok_n, fail_n = 0, 0
local function check(desc, cond)
    if cond then ok_n = ok_n + 1; print("  ok   " .. desc) else fail_n = fail_n + 1; print("  FAIL " .. desc) end
end

-- ---------------------------------------------------------------- mocks
local shown, events, tasks = {}, {}, {}
local function widget(kind) return { new = function(_, o) o = o or {}; o._kind = kind; return o end } end
local UIManager = {
    show = function(_, w) table.insert(shown, w) end,
    close = function(_, w) w._closed = true end,
    scheduleIn = function(_, s, f) table.insert(tasks, f) end,
    nextTick = function(_, f, ...) f(...) end,
    suspend = function() events.suspend = true end,
    askForReboot = function() events.reboot = true end,
    askForPowerOff = function() events.poweroff = true end,
    askForRestart = function(_, msg) events.restart = msg end,
}
local function drain(max_seconds)
    for _ = 1, max_seconds * 10 do
        if #tasks == 0 then return end
        local t = tasks; tasks = {}
        for _, f in ipairs(t) do f() end
        os.execute("sleep 0.1")
    end
end
local Device = {
    model = "KindlePaperWhite5",
    hasWifiToggle = function() return true end,
    canSuspend = function() return true end,
    canReboot = function() return false end,
    canPowerOff = function() return false end,
    getPowerDevice = function() return {
        getCapacity = function() return 87 end, isCharging = function() return true end } end,
}
local NetworkMgr = {
    isWifiOn = function() return true end,
    isConnected = function() return true end,
    getCurrentNetwork = function() return { ssid = "HomeNet" } end,
    getWifiToggleMenuTable = function() return { text = "Wi-Fi connection" } end,
    getInfoMenuTable = function() return { text = "Network info" } end,
    reconnectOrShowNetworkMenu = function(self) events.netmenu = self.wifi_toggle_long_press end,
    toggleWifiOn = function() events.wifion = true end,
    toggleWifiOff = function() events.wifioff = true end,
}
local registered = {}
local function file_mode(p)
    local f = io.open(p, "r")
    if f then
        local ok, _, code = f:read(0)
        f:close()
        if os.execute("test -d '" .. p .. "'") == 0 then return "directory" end
        return "file"
    end
    return nil
end
package.preload["ui/uimanager"] = function() return UIManager end
package.preload["device"] = function() return Device end
package.preload["ui/network/manager"] = function() return NetworkMgr end
package.preload["dispatcher"] = function() return { registerAction = function(_, n, v) registered[n] = v end } end
package.preload["ui/event"] = function() return { new = function(_, name, ...) return { name = name, args = { ... } } end } end
package.preload["ui/widget/infomessage"] = function() return widget("InfoMessage") end
package.preload["ui/widget/confirmbox"] = function() return widget("ConfirmBox") end
package.preload["ui/widget/keyvaluepage"] = function() return widget("KeyValuePage") end
package.preload["ui/widget/textviewer"] = function() return widget("TextViewer") end
package.preload["ui/widget/buttondialog"] = function() return widget("ButtonDialog") end
package.preload["ui/widget/container/widgetcontainer"] = function()
    return { extend = function(_, o) o.__index = o; o.new = function(cls, x) return setmetatable(x or {}, cls) end; return o end }
end
package.preload["logger"] = function() local n = function() end; return { dbg = n, info = n, warn = n } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["ffi/util"] = function() return { template = function(s, ...)
    local a = { ... }; return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end)) end } end
package.preload["libs/libkoreader-lfs"] = function() return { attributes = function(p, k) return file_mode(p) end } end
package.preload["util"] = function() return {
    shell_escape = function(t) return "'" .. t[1]:gsub("'", "'\\''") .. "'" end,
    diskUsage = function() return { total = 6 * 1024 ^ 3, available = 4 * 1024 ^ 3 } end,
    getFriendlySize = function(b) return string.format("%.1f GB", b / 1024 ^ 3) end,
} end
local fake_settings = {}
G_reader_settings = { -- luacheck: ignore
    readSetting = function(_, k) return fake_settings[k] end,
    saveSetting = function(_, k, v) fake_settings[k] = v end,
    delSetting = function(_, k) fake_settings[k] = nil end,
}
package.preload["version"] = function() return { getCurrentRevision = function() return "v2026.07.1" end, getShortVersion = function() return "2026.07.1" end } end
package.preload["ui/otamanager"] = function() return { fetchAndProcessUpdate = function() events.ota = true end } end
-- Column-major results, like lua-ljsqlite3's conn:exec (fed from a JSON-ish dump made by python sqlite3)
package.preload["lua-ljsqlite3/init"] = function()
    return { open = function(path, mode)
        assert(mode == "ro", "db must be opened read-only")
        local f = io.open(path .. ".rows.lua"); if not f then error("cannot open") end; f:close()
        local rows = dofile(path .. ".rows.lua")
        return {
            exec = function(_, sql)
                assert(sql:find("FROM packages p", 1, true), "unexpected query")
                if #rows == 0 then return nil, 0 end
                local res = {}
                for c = 1, 7 do res[c] = {} end
                for r, row in ipairs(rows) do for c = 1, 7 do res[c][r] = row[c] end end
                return res, #rows
            end,
            close = function() end,
        }
    end }
end

-- ---------------------------------------------------------------- load plugin
local khome = dofile(plugin_dir .. "/main.lua")
local fake_ui = { menu = { registerToMainMenu = function(_, p) events.registered = p end },
                  handleEvent = function(_, ev) table.insert(events, ev.name) end, inkterm = {} }
local kh = khome:new{ ui = fake_ui }
kh:init()
local C = require("khome_common")
local P = C.paths

print("Plugin loads and registers")
check("registered with the main menu", events.registered == kh)
check("dispatcher actions", registered.khome_info and registered.khome_wifi_networks and registered.khome_panel)
local mi = {}
kh:addToMainMenu(mi)
local top = mi.khome_kindle
check("Kindle menu in the gear tab", top and top.sorting_hint == "setting" and top.text == "Kindle")
local names = {}
for _, it in ipairs(top.sub_item_table) do table.insert(names, it.text) end
check("sections: " .. table.concat(names, ", "), #names == 7 and names[7] == "Send books over Wi-Fi")

print("Wi-Fi")
local wifi = top.sub_item_table[1].sub_item_table
check("toggle + choose + info", wifi[1].text == "Wi-Fi connection" and wifi[2].text == "Choose network…" and wifi[3].text == "Network info")
wifi[2].callback()
check("choose network forces the list when connected", events.netmenu == true)

print("Kindle info")
shown = {}
top.sub_item_table[2].callback()
local kv = shown[1]
check("KeyValuePage shown", kv and kv._kind == "KeyValuePage")
local map = {}
for _, p in ipairs(kv.kv_pairs) do map[p[1]] = p[2] end
check("model prettified: " .. tostring(map["Model"]), map["Model"] == "Kindle Paperwhite 5")
check("serial: " .. tostring(map["Serial number"]), map["Serial number"] == "G000XXXX12345678")
check("firmware: " .. tostring(map["Firmware"]), map["Firmware"] == "5.18.6 (4612440021)")
check("battery: " .. tostring(map["Battery"]), map["Battery"] == "87% (charging)")
check("storage: " .. tostring(map["Storage"]), map["Storage"] == "4.0 GB free of 6.0 GB")
check("network: " .. tostring(map["Network"]), map["Network"] == "HomeNet")
check("KOReader at boot shown", map["khome at boot"] == "on")
check("session flag: " .. tostring(map["Running in place of the Kindle UI"]),
      map["Running in place of the Kindle UI"] == (expect_session and "yes" or "no"))

print("Apps (KPM)")
local apps = top.sub_item_table[3].sub_item_table_func()
local by = {}
for _, it in ipairs(apps) do by[it.text] = it end
check("refresh + update all present", by["Refresh package list"] and by["Update all apps"])
check("kTerm shows update", by["kTerm  ·  update: 2.6.1"] ~= nil)
check("KOReader shows installed", by["KOReader  ·  installed 2026.7.1"] ~= nil)
check("Jobman shows available", by["Jobman  ·  1.3.0"] ~= nil)
check("locally installed package listed", by["MyTool  ·  installed 0.1.0"] ~= nil)
local kt = by["kTerm  ·  update: 2.6.1"].sub_item_table_func()
check("kTerm: About / Update / Open / Remove", #kt == 4 and kt[2].text == "Update to 2.6.1" and kt[2].enabled and kt[3].text == "Open" and kt[3].enabled)
local ko = by["KOReader  ·  installed 2026.7.1"].sub_item_table_func()
check("KOReader package is protected", #ko == 2 and ko[2].enabled == false)
local jm = by["Jobman  ·  1.3.0"].sub_item_table_func()
check("Jobman: Install 1.3.0", jm[2].text == "Install 1.3.0" and jm[2].enabled)

shown = {}
os.remove(P.var_tmp .. "/kpm-calls")
kt[2].callback()
drain(5)
local calls = C.readAll(P.var_tmp .. "/kpm-calls") or ""
check("update runs: kpm -y install kterm", calls:find("-y install kterm", 1, true) ~= nil)
local tv = shown[#shown]
check("result shown with output", tv and tv._kind == "TextViewer" and tv.text:find("^Done%.") and tv.text:find("Installed 1 package"))
check("ANSI colours stripped", tv and not tv.text:find("\27"))

shown = {}
by["Update all apps"].callback()
drain(5)
calls = C.readAll(P.var_tmp .. "/kpm-calls") or ""
check("update all skips KOReader: " .. calls:gsub("\n", " | "), calls:find("-y install kterm\n", 1, true) and not calls:find("koreader"))

shown = {}
os.execute("echo fail > " .. P.var_tmp .. "/kpm-fail")
jm[2].callback()
drain(5)
tv = shown[#shown]
check("failure reported with exit code", tv and tv.text:find("^Failed %(exit code 3%)"))
os.remove(P.var_tmp .. "/kpm-fail")

shown = {}
kt[4].callback()
check("remove asks first", shown[1] and shown[1]._kind == "ConfirmBox" and shown[1].ok_text == "Remove")

print("Open an app (hand-off to the Kindle UI)")
shown = {}; os.remove(P.handoff)
for i = #events, 1, -1 do if type(events[i]) == "string" then table.remove(events, i) end end
kt[3].callback()
check("confirmation first", shown[1] and shown[1]._kind == "ConfirmBox")
shown[1].ok_callback()
check("KOReader exits", events[#events] == "Exit")
if expect_session then
    check("hand-off file written for khome.sh", (C.readFirstLine(P.handoff) or "") == "kterm")
else
    check("no hand-off file outside a khome session", C.readFirstLine(P.handoff) == nil)
end

print("Terminal")
local term = top.sub_item_table[4].sub_item_table_func()
check("terminal enabled when InkTerm is loaded", term[1].enabled_func() == true)
term[1].callback()
check("opens InkTerm", events[#events] == "InkTermOpen")
check("no kTerm entry", #term == 1)

print("khome settings")
local home = top.sub_item_table[5].sub_item_table_func()
check("autostart on", home[1].checked_func() == true)
home[1].callback()
check("turning off creates KHOME_OFF", C.exists(P.kill_switch) and home[1].checked_func() == false)
home[1].callback()
check("turning on removes it", not C.exists(P.kill_switch))
shown = {}
home[2].callback()
drain(5)
check("Check versions runs khomeupdate.sh check", shown[#shown] and shown[#shown].text and shown[#shown].text:find("fake khomeupdate check"))
check("Updates entry, no badge when nothing is known", home[3].text_func() == "Updates")
shown = {}
home[3].callback()
drain(5)
check("Updates asks khomeupdate.sh, never KOReader's own updater",
    events.ota == nil and shown[#shown] and shown[#shown].text and shown[#shown].text:find("Couldn't check for updates", 1, true))
check("Open Recovery only inside a khome session on a Kindle", home[4].enabled_func() == false)
shown = {}
home[5].callback()
check("log viewer", shown[1] and shown[1].text:find("khome started"))

print("Kindle quick panel (for gestures and home-screen shortcuts)")
shown = {}
kh:onkhomeShowPanel()
local panel = shown[1]
check("panel shown", panel and panel._kind == "ButtonDialog" and panel.title == "Kindle")
check("Wi-Fi button reflects state", panel.buttons[1][1].text == "Wi-Fi off")
panel.buttons[1][1].callback()
check("Wi-Fi off pressed", events.wifioff == true and panel._closed)
shown = {}
kh:onkhomeShowPanel()
shown[1].buttons[2][1].callback()
check("Kindle info from panel", shown[#shown]._kind == "KeyValuePage")
check("Restart greyed out unless the patch enables it", shown[1].buttons[3][1].enabled == false)

print("Power")
local pw = top.sub_item_table[6].sub_item_table_func()
check("sleep enabled", pw[1].enabled_func() == true)
check("restart follows Device:canReboot", pw[2].enabled_func() == false)
pw[1].callback()
check("sleep calls UIManager:suspend", events.suspend == true)

print("No KPM on the device")
P.kpm = "/nonexistent/kpm"
apps = top.sub_item_table[3].sub_item_table_func()
check("explains KPM is missing", #apps == 1 and apps[1].text == "KPM isn't installed on this Kindle")

print(("passed: %d  failed: %d"):format(ok_n, fail_n))
os.exit(fail_n == 0 and 0 or 1)
