--[[
Quick settings: the panel that opens from the status bar.

    require("khomeui_quick").show(shell)

Light, warmth, Wi-Fi, dark mode, sleep, and (in a khome session) restart and power
off. Each control is only offered when the device has it.
--]]

local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")

local Kit = require("khomekit")

local Quick = {}

--- The controls this device has, as { kind = , ... } tables (tested without a screen).
function Quick.controls(device, in_khome_session)
    device = device or Device
    if in_khome_session == nil then in_khome_session = os.getenv("KHOME") == "1" end
    local list = {}
    if device:hasFrontlight() then list[#list + 1] = "light" end
    if device:hasNaturalLight() then list[#list + 1] = "warmth" end
    if device:hasWifiToggle() then list[#list + 1] = "wifi" end
    list[#list + 1] = "dark"
    if device:canSuspend() then list[#list + 1] = "sleep" end
    if in_khome_session then
        if device:canReboot() then list[#list + 1] = "restart" end
        if device:canPowerOff() then list[#list + 1] = "poweroff" end
    end
    return list
end

local function lightRow(shell)
    local powerd = Device:getPowerDevice()
    local lo, hi = powerd.fl_min or 0, powerd.fl_max or 10
    return Kit.stepper{
        title = _("Light"),
        subtitle = _("How bright the screen light is."),
        min = lo, max = hi,
        step = math.max(1, math.floor((hi - lo) / 12 + 0.5)),
        value_func = function()
            if not powerd:isFrontlightOn() then return lo end
            return powerd:frontlightIntensity()
        end,
        format = function(value)
            if value <= lo then return _("Off") end
            return tostring(value)
        end,
        on_change = function(value)
            if value <= lo then
                powerd:turnOffFrontlight()
            else
                if not powerd:isFrontlightOn() then powerd:turnOnFrontlight() end
                powerd:setIntensity(value)
            end
            shell:updateStatus()
        end,
    }
end

local function warmthRow()
    local powerd = Device:getPowerDevice()
    local hi = powerd.fl_warmth_max or 100
    return Kit.stepper{
        title = _("Warmth"),
        subtitle = _("Warmer light is easier on the eyes in the evening."),
        min = 0, max = hi,
        step = math.max(1, math.floor(hi / 12 + 0.5)),
        value_func = function() return powerd:toNativeWarmth(powerd:frontlightWarmth()) end,
        on_change = function(value) powerd:setWarmth(powerd:fromNativeWarmth(value)) end,
    }
end

local function wifiRow(shell)
    local NetworkMgr = require("ui/network/manager")
    return Kit.toggleRow{
        title = _("Wi-Fi"),
        subtitle = _("Needed for the store and for sending books to this device."),
        checked_func = function()
            local ok, on = pcall(NetworkMgr.isWifiOn, NetworkMgr)
            return ok and on
        end,
        on_change = function(on, row)
            local done = function()
                row:update()
                shell:updateStatus()
            end
            if on then
                NetworkMgr:toggleWifiOn(done)
            else
                NetworkMgr:toggleWifiOff(done)
            end
        end,
    }
end

local function darkRow()
    return Kit.toggleRow{
        title = _("Dark mode"),
        subtitle = _("White text on a black background."),
        checked_func = function() return G_reader_settings:isTrue("night_mode") end,
        on_change = function(on)
            UIManager:broadcastEvent(Event:new("SetNightMode", on))
        end,
    }
end

function Quick.show(shell)
    if Quick.panel and Quick.panel.shown then return Quick.panel end
    local controls = Quick.controls()
    local has = {}
    for _i, kind in ipairs(controls) do has[kind] = true end
    Quick.panel = Kit.Panel:new{
        title = _("Quick settings"),
        position = "top",
        build = function(panel, width)
            local group = VerticalGroup:new{ align = "left" }
            local function add(row)
                row:layout(width)
                table.insert(group, row)
            end
            if has.light then add(lightRow(shell)) end
            if has.warmth then add(warmthRow()) end
            if has.wifi then add(wifiRow(shell)) end
            add(darkRow())
            local buttons = { width = width }
            if has.sleep then
                table.insert(buttons, { text = _("Sleep now"), on_tap = function()
                    panel:close()
                    UIManager:nextTick(function() UIManager:broadcastEvent(Event:new("RequestSuspend")) end)
                end })
            end
            if has.restart then
                table.insert(buttons, { text = _("Restart"), on_tap = function()
                    panel:close()
                    UIManager:askForReboot()
                end })
            end
            if has.poweroff then
                table.insert(buttons, { text = _("Power off"), on_tap = function()
                    panel:close()
                    UIManager:askForPowerOff()
                end })
            end
            if #buttons > 0 then
                table.insert(group, VerticalSpan:new{ width = Kit.pad() })
                table.insert(group, Kit.buttonRow(buttons))
            end
            return group
        end,
    }
    return Quick.panel:show()
end

-- The same controls, for the Settings pages.
Quick.lightRow = lightRow
Quick.warmthRow = warmthRow
Quick.wifiRow = wifiRow
Quick.darkRow = darkRow

return Quick
