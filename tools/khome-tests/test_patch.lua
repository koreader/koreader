-- Loads the KOReader patch against minimal mocks of the KOReader modules it uses.
local patch = arg[1]
local executed = {}
os.execute = function(cmd) table.insert(executed, cmd) return 0 end

local function setup(khome)
    package.loaded = { string = string, table = table, os = os, io = io, math = math }
    local device = { isKindle = function() return true end,
                     canReboot = function() return false end,
                     canPowerOff = function() return false end }
    local noop = function() end
    local ui = { event_handlers = { Reboot = noop, PowerOff = noop }, shown = {},
                 reboot_action = "REBOOT", poweroff_action = "POWEROFF" }
    function ui:show(w) table.insert(self.shown, w) end
    function ui:nextTick(f) self.ticked = f end
    package.preload["device"] = function() return device end
    package.preload["ui/uimanager"] = function() return ui end
    package.preload["logger"] = function() return { info = noop } end
    package.preload["gettext"] = function() return function(s) return s end end
    package.preload["ui/widget/confirmbox"] = function()
        return { new = function(_, o) return o end }
    end
    local real_getenv = os.getenv
    os.getenv = function(k) if k == "KHOME" then return khome end return real_getenv(k) end
    dofile(patch)
    os.getenv = real_getenv
    return device, ui, noop
end

local ok_count, fail_count = 0, 0
local function check(desc, cond)
    if cond then ok_count = ok_count + 1; print("  ok   " .. desc)
    else fail_count = fail_count + 1; print("  FAIL " .. desc) end
end

print("Patch without KHOME=1 (KOReader started normally)")
local d, u, noop = setup(nil)
check("canReboot untouched", d:canReboot() == false)
check("Reboot handler untouched", u.event_handlers.Reboot == noop)

print("Patch with KHOME=1")
d, u = setup("1")
check("canReboot true", d:canReboot() == true)
check("canPowerOff true", d:canPowerOff() == true)
u.event_handlers.Reboot()
local box = u.shown[1]
check("Reboot asks for confirmation", box and box.ok_text == "Reboot")
box.ok_callback()
check("confirm runs UIManager.reboot_action", u.ticked == "REBOOT")
os.remove("/var/tmp/khome.action")
d:reboot()
local f = io.open("/var/tmp/khome.action"); local a = f and f:read("*l"); if f then f:close() end
check("reboot() records the action for khome.sh", a == "reboot")
check("reboot() schedules reboot in the background", executed[#executed]:find("sleep 3; reboot%)") ~= nil
      and executed[#executed]:find("&$") ~= nil)
d:powerOff()
f = io.open("/var/tmp/khome.action"); a = f and f:read("*l"); if f then f:close() end
check("powerOff() records the action", a == "poweroff")
u.event_handlers.PowerOff()
check("Power off asks for confirmation", u.shown[2] and u.shown[2].ok_text == "Power off")
os.remove("/var/tmp/khome.action")
print(("passed: %d  failed: %d"):format(ok_count, fail_count))
os.exit(fail_count == 0 and 0 or 1)
