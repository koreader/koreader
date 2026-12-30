local Generic = require("device/generic/device") -- <= look at this file!
local Event = require("ui/event")
local UIManager
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ffi = require("ffi")
local C = ffi.C
require("ffi/linux_input_h")

-- The original Odyssey HD Frontlight (CYBOY3F-BK, OMAP3611) reports
-- CYBOOK_ODYV3 in /proc/device and uses a different display/input stack --
-- see the BookeenOmap subclass at the end of this file.
local function isOmap3611()
    local f = io.open("/proc/device", "r")
    if not f then return false end
    local id = f:read("*l") or ""
    f:close()
    return id:match("^CYBOOK_ODYV3") ~= nil
end
local is_omap = isOmap3611()

local function yes() return true end
local function no() return false end

--[[
Bookeen Devices Serial structure : AABBCDDEGYMDSSSSFL

+---------------------------------------------------+
| AA    | Reseller                                  |
| BB    | Screen Type                               |
| C     | Device Generation                         |
| DD    | Device Color                              |
| E     | Hardware Revision                         |
| G     | Option fitted on the hardware             |
| Y     | Year of manufacture                       |
| M     | Month of manufacture                      |
| D     | Day of manufacture                        |
| SSSS  | Build Number of this day of manufacture   |
| F     | Factory                                   |
| L     | Factory's Line                            |
----------------------------------------------------|

Known models:
    Cybook Orizon                   (CYBOR10-BK):   BK60BK021   2011
    Cybook Orizon                   (CYBOR10-BK):   BK60BK02K   2011
    Cybook Odyssey                  (CYBOY10-ADL):  AL60?????   2011
    Cybook Odyssey HD Frontlight    (CYBOY3F-BK):   BK615BK3F   2012    OMAP 3611
    Cybook Odyssey Frontlight       (CYBOY4F-BK):   ?           2013    OMAP 3611
    Nolim                           (CYBOY4F-CF):   ?           2013    OMAP 3611
    Nolimbook+                      (CYBOY4S-CF):   CF605WE4F   2013    Allwinner A13
    Saraiva Lev                     (CYBOY4S-SA):   ?           2014    Allwinner A13
    Saraiva Lev com luz             (CYBOY4F-SA):   ?           2014    Allwinner A13
    Cybook Odyssey Essential        (CYBOY5S-BK):   ?           2014
    Cybook Odyssey Frontlight 2     (CYBOY5F-BK):   ?           2014
    Cybook Muse                     (CYBME1S-BK):   ?           2014
    Cybook Muse Essential           (CYBFT1S-BK):   ?           2014
    Cybook Muse Frontlight          (CYBFT1F-BK):   BK646BK1F   2014    Allwinner A13
    Cybook Ocean                    (CYBON1F-BK):   BK816BK1F   2014    OMAP 3611
    Cybook Ocean                    (CYBON1F-BK):   BK826BK1F   2014    OMAP 3611
    Cybook Muse Light               (CYBME1F-BK):   BK666BK1F
    Cybook Muse Frontlight 2        (CYBME2F-BK):   BK676BK2F
    Cybook Muse HD                  (CYBFT6F-BK):   BK656GY6F   2016
    Nolimbook HD                    (CYBFT1S-CF):   ?           2014
    Nolimbook HD+                   (CYBFT1F-CF):   ?           2014
    Letto Frontlight                (CYBFT1F-AL):   ?           2014
    Nolim XL (Cybook Ocean)         (?):            CF816WE1F
    Saga                            (CYBSB2F-BK):   BK677BK2F   2017
    Diva                            (CYBD1F-BK):    BK658WE1G   2019
    Diva HD                         (CYBD6F-BK):    ?

Screen Type seems to be XY where
- X is Screen Size (6" or 8")
- Y is still unknown

Sources:
* https://blog.soutade.fr/post/2015/03/game_over.html#comment_291
* https://github.com/yoannsculo/blog/blob/master/devices/index.html.markdown2#L12
--]]

local function getSerial()
    local std_out = io.popen("nvram -s|cut -d= -f2")
    local serial = nil
    if std_out ~= nil then
        serial = std_out:read()
        std_out:close()
    end
    -- `nvram` fails outright when /priv is mounted read-only or the private
    -- partition was wiped (S40factory_reset.sh erases it), and then `cut` yields
    -- an empty line rather than nothing at all. Normalise every such case to nil
    -- so the accessors below can report "unknown" instead of indexing a string
    -- that is too short, or returning nil out of tonumber() and having callers
    -- silently compare nil against a generation constant.
    if serial == "" then
        serial = nil
    end
    return serial
end

local Bookeen = Generic:extend{
    model = "Bookeen",
    ota_model = "bookeen",
    isBookeen = yes,
    hasKeys = yes,
    hasOTAUpdates = yes,
    hasWifiManager = yes,
    hasFastWifiStatusQuery = yes,
    hasWifiRestore = yes,
    canReboot = yes,
    canPowerOff = yes,
    canSuspend = yes,
    canHWInvert = no,
    isTouchDevice = yes,
    isAlwaysPortrait = yes,
    hasMultitouch = yes,
    hasFrontlight = yes,
    touch_switch_xy = true,
    touch_mirrored_x = true,
    display_dpi = 212,
    serial = getSerial(),
    just_toggled_frontlight = 0
}

-- All of the below decode fixed offsets of the 18-char serial documented at the
-- top of this file. Every one returns nil when the serial is missing or too
-- short, rather than raising: `nvram` is not guaranteed to work (see getSerial),
-- and none of these values is important enough to abort startup over. Callers
-- MUST therefore treat nil as "unknown" and pick a safe default -- do not
-- compare the result against a generation constant and assume a false result
-- means "some other generation".
local function serialField(serial, first, last)
    if type(serial) ~= "string" or #serial < last then
        return nil
    end
    return serial:sub(first, last)
end

function Bookeen:getReseller()
    return serialField(self.serial, 1, 2)
end

function Bookeen:getScreenType()
    return tonumber(serialField(self.serial, 3, 4) or "", 16)
end

function Bookeen:getDeviceGeneration()
    return tonumber(serialField(self.serial, 5, 5) or "", 16)
end

function Bookeen:getDeviceColor()
    return serialField(self.serial, 6, 7)
end

function Bookeen:getHardwareRevision()
    return tonumber(serialField(self.serial, 8, 8) or "", 16)
end

function Bookeen:getHardwareOptions()
    return tonumber(serialField(self.serial, 9, 9) or "", 16)
end

local function bookeenEnableWifi(toggle)
    local ok
    if toggle == 1 then
        logger.info("Bookeen: enabling Wifi")
        ok = os.execute("./wlan.sh start")
    else
        logger.info("Bookeen: disabling Wifi")
        ok = os.execute("./wlan.sh stop")
    end
    return ok == 0
end

function Bookeen:initNetworkManager(NetworkMgr)
    function NetworkMgr:turnOffWifi(complete_callback)
        os.execute("./restore-wifi-async.sh stop")
        self:releaseIP()
        bookeenEnableWifi(0)
        if complete_callback then
            complete_callback()
        end
    end

    function NetworkMgr:turnOnWifi(complete_callback, interactive)
        if not bookeenEnableWifi(1) then
            logger.warn("Bookeen: wlan.sh start failed")
            return false
        end
        return self:reconnectOrShowNetworkMenu(complete_callback, interactive)
    end

    function NetworkMgr:getNetworkInterfaceName()
        return "wlan0"
    end

    NetworkMgr:setWirelessBackend(
        "wpa_supplicant", {ctrl_interface = "/var/run/wpa_supplicant/wlan0"})

    function NetworkMgr:obtainIP()
        os.execute("./obtain-ip.sh")
    end
    function NetworkMgr:releaseIP()
        os.execute("./release-ip.sh")
    end
    function NetworkMgr:restoreWifiAsync()
        os.execute("./restore-wifi-async.sh")
    end

    NetworkMgr.isWifiOn = NetworkMgr.sysfsWifiOn
    NetworkMgr.isConnected = NetworkMgr.ifHasAnAddress
    NetworkMgr.interface = NetworkMgr:getNetworkInterfaceName()

    -- Same guard kobo has: if we were launched with the module loaded but no
    -- address (a supplicant that died, a lease that was never obtained, or the
    -- stock reader having left the radio on), the state is inconsistent and every
    -- beforeWifiAction would see isWifiOn() and skip connecting. Tear it down so
    -- the first request starts clean.
    if NetworkMgr:isWifiOn() and not NetworkMgr:isConnected() then
        logger.info("Bookeen Wi-Fi: left in an inconsistent state, resetting")
        NetworkMgr:releaseIP()
        bookeenEnableWifi(0)
    end
end


-- input events
function Bookeen:initEventAdjustHooks()
    if self.touch_switch_xy and self.touch_mirrored_x then
        self.input:registerEventAdjustHook(
            self.input.adjustTouchSwitchAxesAndMirrorX,
            (self.screen:getWidth() - 1)
        )
    end
end

function Bookeen:initScreen()
    return require("ffi/framebuffer_mxcfb"):new{device = self, debug = logger.dbg, is_always_portrait = self.isAlwaysPortrait()}
end

function Bookeen:initPowerd()
    return require("device/bookeen/powerd"):new{device = self}
end

function Bookeen:initInput()
    self.input:open("/dev/input/event0") -- Face buttons
    self.input:open("/dev/input/event1") -- Power button
    self.input:open("/dev/input/event2") -- Touch screen

    -- Accelerometer. Probe for the node instead of inferring it from the serial:
    -- getDeviceGeneration() reads a single hex digit out of `nvram -s` output, and
    -- gets it wrong whenever nvram is unreadable or the serial is formatted
    -- unexpectedly -- in which case this used to be a *fatal* open() on hardware
    -- that has no accelerometer at all (the Muse/Ocean generation). devtmpfs only
    -- creates nodes that exist, so lfs is authoritative where the serial is not.
    --
    -- Note nothing reads this device yet: hasGSensor is still `no`, so there is no
    -- consumer for its events anywhere in the tree, and the knxjif driver reports
    -- nothing until its `enable` sysfs knob is written anyway. It is opened only so
    -- the fd exists, so failing to open it is in no way fatal.
    if lfs.attributes("/dev/input/event3", "mode") == "char device" then
        self.input:open("/dev/input/event3")
    else
        logger.dbg("Bookeen: no accelerometer at /dev/input/event3, skipping")
    end

    self.input.handleTouchEv = self.input.handleBookeenTouchEvent
    self:initEventAdjustHooks()

    -- Charger/USB uevents, via the forked helper in input-bookeen.h. There is
    -- plenty of room: input.c's inputfds array holds 8 fds and we have used 4.
    -- (The old "no free slots :(" comment here was simply wrong.)
    self.input:open("fake_events")
end

function Bookeen:init()
    self.screen = self:initScreen()
    self.powerd = self:initPowerd()
    self.input = require("device/input"):new{
        device = self,
        event_map = {
            [407] = "LPgFwd",
            [158] = "LPgBack",
            [139] = "Home",
            [116] = "Power",
            [353] = "Light",
        },
        event_map_adapter = {
            Light = function(ev)
                if self.input:isEvKeyRelease(ev) then
                    self.powerd:toggleFrontlight()
                end
            end,
        }
    }

    if self:getDeviceGeneration() == 0x6 then
        -- On the Cybook Muse Frontlight and Ocean
        -- pressing the Home button 1 second toggle the frontlight
        self.input.event_map_adapter.Home = function(ev)
            if self.input:isEvKeyRepeat(ev) then
                self.just_toggled_frontlight = 1
                self.powerd:toggleFrontlight()
                if self.powerd:isFrontlightOn() and self.powerd:frontlightIntensity() == 0 then
                    self.powerd:setIntensity(1)
                end
            elseif self.input:isEvKeyRelease(ev) then
                if self.just_toggled_frontlight == 1 then
                   self.just_toggled_frontlight = 0
                else
                   return Event:new("Home")
                end
            end
        end
    end

    self:initInput()

    local rotation_mode = self.screen.DEVICE_ROTATED_UPRIGHT
    self.screen.native_rotation_mode = rotation_mode
    self.screen.cur_rotation_mode = rotation_mode

    Generic.init(self)
end

function Bookeen:supportsScreensaver() return true end

-- platform/bookeen/koreader.sh copies itself to /tmp and re-execs from there
-- before doing anything else, so these are "what is currently running" versus
-- "what is installed". They differ exactly when an update replaced the launcher
-- underneath us, which reader.lua turns into a prompt to fully exit (a restart
-- alone would keep running the old script, since the loop lives inside it).
--
-- Both paths are md5'd rather than compared by mtime because the OTA extractor
-- preserves timestamps. sumFile returns nil for a missing file, and nil == nil
-- would wrongly read as "up to date", so require an actual hash from the
-- installed copy -- which is also what makes this correct when reader.lua was
-- launched by hand instead of through the launcher: no /tmp/koreader.sh exists,
-- so the comparison is nil vs. a hash, i.e. false... and that would nag on every
-- manual start. Hence the explicit "not running from the launcher" escape.
function Bookeen:isStartupScriptUpToDate()
    if lfs.attributes("/tmp/koreader.sh", "mode") ~= "file" then
        -- Not started via koreader.sh at all; there is nothing to be stale.
        return true
    end
    local md5 = require("ffi/MD5")
    local installed = md5.sumFile("koreader.sh")
    if not installed then
        return true
    end
    return md5.sumFile("/tmp/koreader.sh") == installed
end

function Bookeen:setDateTime(year, month, day, hour, min, sec)
    if hour == nil or min == nil then return true end
    local command
    if year and month and day then
        command = string.format("date -s '%d-%d-%d %d:%d:%d'", year, month, day, hour, min, sec)
    else
        command = string.format("date -s '%d:%d'",hour, min)
    end

    if os.execute(command) == 0 then
        os.execute('hwclock -u -w')
        return true
    else
        return false
    end
end

function Bookeen:UIManagerReady(uimgr)
    UIManager = uimgr
end

function Bookeen:setEventHandlers(uimgr)
    UIManager.event_handlers.Suspend = function()
        self:onPowerEvent("Suspend")
    end
    UIManager.event_handlers.Resume = function()
        self:onPowerEvent("Resume")
    end
    UIManager.event_handlers.PowerPress = function()
        UIManager:scheduleIn(2, UIManager.poweroff_action)
    end
    UIManager.event_handlers.PowerRelease = function()
        if not UIManager._entered_poweroff_stage then
            UIManager:unschedule(UIManager.poweroff_action)
            if self.screen_saver_mode then
                if self.screen_saver_lock then
                    UIManager.event_handlers.Suspend()
                else
                    UIManager.event_handlers.Resume()
                end
            else
                UIManager.event_handlers.Suspend()
            end
        end
    end
    UIManager.event_handlers.Light = function()
        self:getPowerDevice():toggleFrontlight()
    end
    UIManager.event_handlers.Charging = function()
        self:_beforeCharging()
        -- Plug/unplug wakes the device (the AXP20 IRQ is a wakeup source), so put it back.
        if self.screen_saver_mode and not self.screen_saver_lock then
            UIManager.event_handlers.Suspend()
        end
    end
    UIManager.event_handlers.NotCharging = function()
        self:usbPlugOut()
        self:_afterNotCharging()
        if self.screen_saver_mode and not self.screen_saver_lock then
            UIManager.event_handlers.Suspend()
        end
    end
    UIManager.event_handlers.UsbPlugIn = function()
        self:_beforeCharging()
        if self.screen_saver_mode and not self.screen_saver_lock then
            UIManager.event_handlers.Suspend()
        end
    end
    UIManager.event_handlers.UsbPlugOut = function()
        self:usbPlugOut()
        self:_afterNotCharging()
        if self.screen_saver_mode and not self.screen_saver_lock then
            UIManager.event_handlers.Suspend()
        end
    end
end

function Bookeen:suspend()
    if self:hasWifiToggle() then
        local network_manager = require("ui/network/manager")
        if network_manager:isWifiOn() then
            logger.info("Bookeen suspend: had to kill Wi-Fi")
            network_manager:disableWifi()
        end
    end

    os.execute("sync")

    logger.info("Bookeen suspend: going to sleep . . .")
    local ret = ffiUtil.writeToSysfs("mem", "/sys/power/state")

    if ret then
        logger.info("Bookeen suspend: woke up!")
    else
        logger.warn("Bookeen suspend: the kernel refused to enter suspend!")
    end
end

function Bookeen:resume()
    UIManager:unschedule(self.suspend)
end

function Bookeen:powerOff()
    os.execute("/bin/busybox poweroff")
end

function Bookeen:reboot()
    os.execute("/bin/busybox reboot")
end

-- OMAP3611 models: original Cybook Odyssey HD Frontlight (CYBOY3F-BK).
local BookeenOmap = Bookeen:extend{
    hasMultitouch = no,
}

function BookeenOmap:initScreen()
    return require("ffi/framebuffer_omap3epfb"):new{device = self, debug = logger.dbg, is_always_portrait = self.isAlwaysPortrait()}
end

function BookeenOmap:initInput()
    -- event0 = TWL4030 keypad, event1 = mma7660 accelerometer joystick,
    -- event2 = etk2136 touchscreen, event3 = twl4030 power button.
    self.input:open("/dev/input/event0") -- Keypad / side keys
    self.input:open("/dev/input/event2") -- Touch screen
    self.input:open("/dev/input/event3") -- Power button

    -- The etk2136 is a single-touch panel: ABS_X/ABS_Y plus EV_KEY BTN_TOUCH
    -- (1/0), no ABS_PRESSURE, and its coordinates are in landscape framebuffer
    -- space.  The single-touch handler does the slot bookkeeping; the adjust
    -- hook translates BTN_TOUCH into contact down/up and maps the coordinates
    -- (it runs before the handlers see the event).
    self.input.handleTouchEv = self.input.handleTouchEvLegacy
    local touching = false
    self.input:registerEventAdjustHook(function(input, ev)
        if ev.type == C.EV_KEY and ev.code == C.BTN_TOUCH then
            touching = ev.value ~= 0
            -- Both edges: the kernel may not send ABS events again when the
            -- tap landed on the same spot.
            input:setCurrentMtSlotChecked("id", touching and 1 or -1)
        elseif ev.type == C.EV_ABS then
            -- Raw panel space -> KOReader portrait space:
            --   x = rawY
            --   y = floor(1022 - 0.936 * rawX + 0.5)
            -- Two-point calibration: tapping lines at y=200 and y=900 maps
            -- rawX 878 -> 200, rawX 130 -> 900.
            if ev.code == C.ABS_X then
                ev.code = C.ABS_Y
                ev.value = math.floor(1022 - 0.936 * ev.value + 0.5)
            elseif ev.code == C.ABS_Y then
                ev.code = C.ABS_X
            end
            if touching and (ev.code == C.ABS_X or ev.code == C.ABS_Y) then
                input:setCurrentMtSlotChecked("id", 1)
            end
        end
    end)

    -- "fake_events" is not opened: the forked helper of input-bookeen.h does
    -- not work here (its pipe write end closes immediately -> EPIPE from
    -- waitForEvent spins the input loop).
end

function BookeenOmap:initPowerd()
    return require("device/bookeen/powerd_omap"):new{device = self}
end

function BookeenOmap:initNetworkManager(NetworkMgr)
    -- The stock bookeen Wi-Fi helpers (wlan.sh, obtain-ip.sh, release-ip.sh)
    -- drive the CYBOY5F unit: an rtl8188eu module on interface wlan0 with the
    -- wext driver backend.  The OMAP3611 unit has a TI chip on interface
    -- tiwlan0, loaded by /etc/init.d/wlan, and wpa_supplicant needs the tiwlan
    -- driver backend (-Dtiwlan).
    local WIFACE = "tiwlan0"
    local WPA_CTRL = "/var/run/wpa_supplicant"

    -- The boot helper (or an earlier session) may have written a config with a
    -- saved network.  If there is none, make an empty one: KOReader adds the
    -- networks through the control interface.  The second return value tells
    -- whether the config already carries a network (the supplicant will then
    -- associate on its own).
    local function supplicant_conf()
        local conf = "/tmp/wpa_supplicant.conf"
        local f = io.open(conf, "r")
        if f then
            local content = f:read("*a") or ""
            f:close()
            return conf, content:find("network=", 1, true) ~= nil
        end
        conf = "/tmp/koreader_wpa_supplicant.conf"
        f = io.open(conf, "w")
        if f then
            f:write("ctrl_interface=", WPA_CTRL, "\n")
            f:write("ctrl_interface_group=0\n")
            f:write("update_config=0\n")
            f:close()
            return conf, false
        end
    end

    local function wait_for_supplicant_socket(iterations)
        for i = 1, iterations or 20 do
            if lfs.attributes(WPA_CTRL .. "/" .. WIFACE, "mode") == "socket" then
                return true
            end
            ffiUtil.usleep(250000)
        end
        return false
    end

    local function start_supplicant(conf)
        if os.execute("pidof wpa_supplicant >/dev/null 2>&1") == 0 then
            return true
        end
        conf = conf or supplicant_conf()
        if conf then
            return os.execute("/usr/sbin/wpa_supplicant -B -Dtiwlan -i " .. WIFACE .. " -c " .. conf) == 0
        end
        return false
    end

    function NetworkMgr:turnOffWifi(complete_callback)
        logger.info("Bookeen OMAP: disabling Wi-Fi")
        self:releaseIP()
        os.execute("killall wpa_supplicant 2>/dev/null")
        os.execute("/etc/init.d/wlan stop >/dev/null 2>&1")
        if complete_callback then
            complete_callback()
        end
    end

    function NetworkMgr:turnOnWifi(complete_callback, interactive)
        logger.info("Bookeen OMAP: enabling Wi-Fi")
        os.execute("/etc/init.d/wlan start >/dev/null 2>&1")
        local conf, has_saved_network = supplicant_conf()
        start_supplicant(conf)
        wait_for_supplicant_socket(20)
        if has_saved_network then
            -- The supplicant associates to its saved network on its own; grab
            -- a lease for it too, because callers like the ZenOS panel stub
            -- reconnectOrShowNetworkMenu() and only run obtainIP() after their
            -- own authentication.  (An empty config cannot associate, so
            -- don't wait for it: the network list must show up right away.)
            for i = 1, 40 do
                if self:isConnected() then
                    break
                end
                local f = io.open("/sys/class/net/" .. WIFACE .. "/operstate", "r")
                local state = f and f:read("*l")
                if f then f:close() end
                if state == "up" then
                    self:obtainIP()
                    break
                end
                ffiUtil.usleep(250000)
            end
        end
        return self:reconnectOrShowNetworkMenu(complete_callback, interactive)
    end

    function NetworkMgr:getNetworkInterfaceName()
        return WIFACE
    end

    NetworkMgr:setWirelessBackend(
        "wpa_supplicant", {ctrl_interface = WPA_CTRL .. "/" .. WIFACE})

    function NetworkMgr:obtainIP()
        -- BusyBox 1.16 udhcpc (no -A/-S flags); detached so the UI stays responsive
        os.execute("killall udhcpc 2>/dev/null; /sbin/udhcpc -i " .. WIFACE
            .. " -s /usr/share/udhcpc/default.script -t 5 -T 3 -b >/dev/null 2>&1 &")
    end

    function NetworkMgr:releaseIP()
        os.execute("killall udhcpc 2>/dev/null; /sbin/ifconfig " .. WIFACE .. " 0.0.0.0 2>/dev/null")
    end

    local function restore_saved_network(wcli, ssid_hex, network)
        -- ADD_NETWORK returns a numeric string on success or FAIL on rejection.
        local id = wcli:addNetwork()
        id = tonumber(id)
        if not id then
            logger.warn("Bookeen OMAP: could not add saved Wi-Fi network")
            return false
        end

        local key, value = "key_mgmt", "NONE"
        if network.psk then
            key, value = "psk", network.psk
        elseif network.password and #network.password > 0 then
            key, value = "psk", '"' .. network.password .. '"'
        end

        if wcli:setNetwork(id, "ssid", ssid_hex) == "OK" and wcli:setNetwork(id, key, value) == "OK" then
            -- Unlike SET_NETWORK, enableNetworkByID returns the raw reply.
            local reply = wcli:enableNetworkByID(id)
            if reply == "OK\n" or reply == "OK" then
                return true
            end
        end

        logger.warn("Bookeen OMAP: could not configure or enable a saved Wi-Fi network")
        if wcli:removeNetwork(id) ~= "OK" then
            logger.warn("Bookeen OMAP: could not remove the failed Wi-Fi network entry")
        end
        return false
    end

    function NetworkMgr:restoreWifiAsync()
        -- Called at startup/resume when Wi-Fi was on: bring the radio and the
        -- supplicant back, feed the supplicant the networks KOReader has saved
        -- (a fresh supplicant has none), then grab a lease in the background.
        logger.info("Bookeen OMAP: restoring Wi-Fi")
        os.execute("/etc/init.d/wlan start >/dev/null 2>&1")
        local conf, has_saved_network = supplicant_conf()
        if not start_supplicant(conf) then
            logger.warn("Bookeen OMAP: could not start Wi-Fi supplicant")
            return
        end
        if not wait_for_supplicant_socket(40) then
            logger.warn("Bookeen OMAP: Wi-Fi control socket did not appear")
            return
        end
        local saved
        if not has_saved_network then
            saved = self:getAllSavedNetworks()
            if not saved or not saved.data or not next(saved.data) then
                return
            end
        end

        local WpaClient = require("lj-wpaclient/wpaclient")
        local wcli = WpaClient.new(WPA_CTRL .. "/" .. WIFACE)
        if not wcli then
            logger.warn("Bookeen OMAP: could not open Wi-Fi control socket")
            return
        end

        local ready = false
        if has_saved_network then
            -- The boot config on disk does not prove that the live supplicant
            -- loaded it. Check its enabled networks without replaying credentials.
            local configured = wcli:listNetworks()
            for _, network in ipairs(configured or {}) do
                local flags = network.flags or ""
                if tonumber(network.id) and not flags:find("[DISABLED]", 1, true)
                    and not flags:find("[TEMP-DISABLED]", 1, true) then
                    ready = true
                    break
                end
            end
            if not ready then
                logger.warn("Bookeen OMAP: no enabled Wi-Fi networks in the live supplicant")
            end
        else
            local bin_to_hex = require("ffi/sha2").bin_to_hex
            for ssid, network in pairs(saved.data) do
                if restore_saved_network(wcli, bin_to_hex(ssid), network) then
                    ready = true
                end
            end
        end
        wcli:close()
        if not ready then
            return
        end
        self:obtainIP()
    end

    NetworkMgr.isWifiOn = NetworkMgr.sysfsWifiOn
    NetworkMgr.isConnected = NetworkMgr.ifHasAnAddress
    NetworkMgr.interface = NetworkMgr:getNetworkInterfaceName()
    -- No "inconsistent state" teardown here: at boot the shim's Wi-Fi helper
    -- may still be associating/DHCPing, and tearing that down would race it.
end

function BookeenOmap:powerOff()
    -- /bin/busybox on this unit has no poweroff applet; use sysvinit halt
    -- (poweroff is a symlink to it): -f = sync + kernel power-off.
    os.execute("/sbin/poweroff -f")
end

function BookeenOmap:reboot()
    os.execute("/sbin/reboot -f")
end

return is_omap and BookeenOmap or Bookeen
