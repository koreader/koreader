--[[
khome: adds "Reboot the device" and "Power off" to KOReader's Exit menu
on Kindle, but only when KOReader is running in place of the Kindle UI
(khome.sh sets KHOME=1). In every other case this patch does nothing.

Without it there's no clean way to restart or power off, because the Kindle's
own power dialog is part of the UI we stopped.

Installed to koreader/patches/ by khomectl.sh. "2-" = runs once UIManager exists,
before any menu is built.
--]]

if os.getenv("KHOME") ~= "1" then return end

local Device = require("device")
if not Device:isKindle() then return end

local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")

local ACTION_FILE = "/var/tmp/khome.action"

-- Tell khome.sh why KOReader is about to exit, then do it in the background
-- so KOReader can finish saving and quit first.
local function schedule(action, command)
    local f = io.open(ACTION_FILE, "w")
    if f then
        f:write(action, "\n")
        f:close()
    end
    logger.info("khome: scheduling", action)
    os.execute("sync; (sleep 3; " .. command .. ") >/dev/null 2>&1 &")
end

local function yes() return true end
Device.canReboot = yes
Device.canPowerOff = yes

function Device:reboot()
    schedule("reboot", "reboot")
end

function Device:powerOff()
    schedule("poweroff", "shutdown -h now || poweroff")
end

-- The generic handlers were registered (as no-ops) before this patch ran,
-- because canReboot/canPowerOff were false then. Register real ones.
UIManager.event_handlers.Reboot = function(message_text)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = message_text or _("Are you sure you want to reboot the device?"),
        ok_text = _("Reboot"),
        ok_callback = function()
            UIManager:nextTick(UIManager.reboot_action)
        end,
    })
end

UIManager.event_handlers.PowerOff = function(message_text)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = message_text or _("Are you sure you want to power off the device?"),
        ok_text = _("Power off"),
        ok_callback = function()
            UIManager:nextTick(UIManager.poweroff_action)
        end,
    })
end
