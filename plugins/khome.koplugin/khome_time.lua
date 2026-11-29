--[[
The right time, by itself.

With the Kindle's own interface gone nothing keeps the clock right, so khome asks the
internet for the time whenever Wi-Fi connects (at most every few hours), quietly and
without holding anything up. The time zone is a separate choice (Settings, Display).

    local Time = require("khome_time")
    Time.available()             -- can this device set its clock? (needs root and an NTP tool)
    Time.enabled()               -- is "set the time automatically" on? (default: yes)
    Time.setEnabled(bool)
    Time.maybeSync()             -- sync if it is due; for when Wi-Fi comes up
    Time.sync(function(ok) end)  -- sync now

After a successful sync the event KhomeTimeChanged is broadcast, so clocks on screen
can be redrawn.

The work is done by the same tools KOReader's own "Synchronize time" uses (busybox
ntpd, or ntpdate, which is what Kindles have), in the background, with a watchdog so a
dead network can't leave a process behind.
--]]

local C = require("khome_common")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local Time = {}

Time.SERVER = "pool.ntp.org"
Time.EVERY = 6 * 3600 -- seconds between automatic syncs
Time.TIMEOUT = 30     -- seconds before giving up on the time server

--- The command that sets the clock from the internet, or nil when this device has none.
-- `which(name)` and `symlink_target(path)` are for tests.
function Time.command(which, symlink_target)
    which = which or util.which
    symlink_target = symlink_target or function(path)
        local sym = lfs.symlinkattributes(path)
        return sym and sym.mode == "link" and sym.target or nil
    end
    local ntpd = which("ntpd")
    if ntpd then
        -- Only busybox's ntpd: others take different options.
        local target = symlink_target(ntpd)
        if target and target:sub(-7) == "busybox" then
            return "ntpd -q -n -p " .. Time.SERVER
        end
    end
    if which("ntpdate") then
        return "ntpdate " .. Time.SERVER
    end
    return nil
end

local function isRoot()
    local ok, uid = pcall(function()
        local ffi = require("ffi")
        require("ffi/posix_h")
        return ffi.C.getuid()
    end)
    return ok and uid == 0
end

--- Can this device set its own clock? (Setting the time needs root.)
function Time.available()
    if Time._available == nil then
        Time._available = isRoot() and Time.command() ~= nil
    end
    return Time._available
end

function Time.enabled()
    return G_reader_settings:nilOrTrue("khome_auto_time")
end

function Time.setEnabled(on)
    G_reader_settings:saveSetting("khome_auto_time", on and true or false)
end

--- Is an automatic sync due? `now` and `last` are for tests.
function Time.due(now, last)
    now = now or os.time()
    if last == nil then last = G_reader_settings:readSetting("khome_time_synced") end
    last = tonumber(last) or 0
    -- A clock that went backwards (it was wrong, or reset) is due at once.
    return now < last or now - last >= Time.EVERY
end

--- The whole job as one shell command: ask, give up after TIMEOUT seconds, and on
-- success write the time to the hardware clock and tell the Kindle's own system.
function Time.script(command)
    return string.format([[
%s >/dev/null 2>&1 &
pid=$!
( i=%d
  while [ $i -gt 0 ] && kill -0 $pid 2>/dev/null; do sleep 1; i=$((i-1)); done
  [ $i -eq 0 ] && kill $pid 2>/dev/null ) &
watchdog=$!
wait $pid 2>/dev/null
rc=$?
kill $watchdog 2>/dev/null
[ $rc -eq 0 ] || exit $rc
hwclock -u -w >/dev/null 2>&1
[ -x /usr/sbin/setdate ] && /usr/sbin/setdate "$(date +%%s)" >/dev/null 2>&1
exit 0]], command, Time.TIMEOUT)
end

--- Set the clock from the internet now. callback(ok) when done; never shows anything.
function Time.sync(callback)
    local command = Time.available() and Time.command()
    if not command then
        if callback then callback(false) end
        return false
    end
    if Time._running then return false end
    Time._running = true
    C.runQuiet(Time.script(command), function(code)
        Time._running = false
        local ok = code == 0
        if ok then
            G_reader_settings:saveSetting("khome_time_synced", os.time())
            UIManager:broadcastEvent(Event:new("KhomeTimeChanged"))
        else
            logger.info("khome: the time server did not answer (code", code, ")")
        end
        if callback then callback(ok) end
    end)
    return true
end

--- For when Wi-Fi comes up: sync if automatic time is on and one is due.
function Time.maybeSync()
    if not (Time.enabled() and Time.available() and Time.due()) then return false end
    return Time.sync()
end

return Time
