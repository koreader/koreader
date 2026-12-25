local BasePowerD = require("device/generic/powerd")

local base_path = '/sys/class/power_supply/battery/'

local Bookeen_PowerD = BasePowerD:new{
    fl_min = 0,
    fl_max = 255,
    is_charging = nil,
    capacity_file = base_path .. 'capacity',
    status_file = base_path .. 'status',
}

function Bookeen_PowerD:init()
end

function Bookeen_PowerD:frontlightIntensityHW()
    local std_out = io.popen('/bin/frontlight', "r")
    if std_out then
        local output = std_out:read("*all")
        std_out:close()
        return 255 - tonumber(output)
    end
    return 0
end

function Bookeen_PowerD:setIntensityHW(intensity)
    local inv_intensity = 255 - intensity
    local std_out = io.popen('/bin/frontlight ' .. tostring(inv_intensity))
    if std_out then
        std_out:close()
    end
    self:_decideFrontlightState()
end

function Bookeen_PowerD:getCapacityHW()
    return self:read_int_file(self.capacity_file)
end

function Bookeen_PowerD:isChargingHW()
    return self:read_str_file(self.status_file) == "Charging"
end

-- NOTE: These two used to be empty overrides, which silently broke suspend in two ways:
--       the Suspend/Resume Events were never broadcast (so plugins, and the frontlight,
--       never learned about it), and input was never inhibited, so a keypress during the
--       screensaver would leak through. Both matter now that the power button actually
--       reaches onPowerEvent (c.f. Bookeen:setEventHandlers). Modelled on cervantes/powerd.
function Bookeen_PowerD:beforeSuspend()
    -- The frontlight is a separate rail from the panel and stays lit across `mem` suspend,
    -- so drive it to 0 explicitly. Do *not* go through turnOffFrontlight(): that records
    -- fl_was_on for the interactive toggle, which would then fight the user's own setting.
    -- self.fl_intensity is left untouched, so afterResume can just re-assert it.
    if self:isFrontlightOn() then
        self:setIntensityHW(self.fl_min)
    end

    -- Inhibit user input and emit the Suspend event.
    self.device:_beforeSuspend()
end

function Bookeen_PowerD:afterResume()
    -- MONOTONIC doesn't tick across suspend, so the cached capacity is stale by definition.
    self:invalidateCapacityCache()

    -- Re-assert whatever the frontlight was set to before we zeroed it above. Note this
    -- reads fl_intensity rather than querying /bin/frontlight: the hardware value is 0
    -- right now, so probing it would latch the off state permanently.
    if self:isFrontlightOn() then
        self:setIntensityHW(self.fl_intensity)
    end

    -- Restore user input and emit the Resume event.
    self.device:_afterResume()
end

-- ---------------------------------------------------------------------------
-- OMAP3611 models (Odyssey HD Frontlight, CYBOY3F-BK; /proc/device =
-- CYBOOK_ODYV3): no /bin/frontlight helper (brightness is
-- /sys/class/leds/frontlight/brightness, 0..255) and no power_supply class.
-- Battery and charging come from the TWL4030 MADC via /dev/twl4030-madc:
-- ioctl 0x6000 (TWL4030_MADC_IOCX_ADC_RAW_READ), 16-byte struct
-- {u32 channel; u16; int status; u16 result}; channel 12 = VBAT (divider 1/4),
-- channel 8 = VBUS (divider 3/14); 10-bit ADC, 1.5 V reference.
-- ---------------------------------------------------------------------------
local function isOmap3611()
    local f = io.open("/proc/device", "r")
    if not f then return false end
    local id = f:read("*l") or ""
    f:close()
    return id:match("^CYBOOK_ODYV3") ~= nil
end

local BookeenOmap_PowerD = Bookeen_PowerD:extend{}

local madc_fd = nil

local function madc_read(channel)
    local ffi = require("ffi")
    pcall(require, "ffi/posix_h") -- declares open()/ioctl() in ffi.C
    local ok, C = pcall(function() return ffi.C end)
    if not ok or not C then return nil end
    if not madc_fd then
        madc_fd = C.open("/dev/twl4030-madc", 2) -- O_RDWR
    end
    if not madc_fd or madc_fd < 0 then
        madc_fd = nil
        return nil
    end
    local buf = ffi.new("unsigned char[16]")
    buf[0] = channel
    if C.ioctl(madc_fd, 0x6000, buf) ~= 0 then
        return nil
    end
    -- offset 8: status (int), offset 12: result (u16)
    local status = ffi.cast("int*", buf + 8)[0]
    if status ~= 0 then return nil end
    return ffi.cast("unsigned short*", buf + 12)[0]
end

-- raw 10-bit value -> millivolts (1.5 V ref, divider ratio applied)
local function madc_raw_to_mv(raw, num, den)
    -- voltage at pin (mV) = raw * 1500 / 1023 ; input = pin * den / num
    return raw * 1500 * den / (1023 * num)
end

-- Li-ion resting-ish voltage -> percent (piecewise linear, mV -> %)
local volts_pct = {
    { 4200, 100 }, { 4150, 95 }, { 4100, 90 }, { 4050, 85 }, { 4000, 80 },
    { 3950, 72 }, { 3900, 64 }, { 3850, 54 }, { 3800, 44 }, { 3750, 34 },
    { 3700, 24 }, { 3650, 16 }, { 3600, 10 }, { 3550, 6 }, { 3500, 3 },
    { 3400, 0 },
}

local function mv_to_pct(mv)
    if mv >= volts_pct[1][1] then return 100 end
    for i = 1, #volts_pct - 1 do
        local hi, lo = volts_pct[i], volts_pct[i + 1]
        if mv >= lo[1] then
            local frac = (mv - lo[1]) / (hi[1] - lo[1])
            return math.floor(lo[2] + frac * (hi[2] - lo[2]) + 0.5)
        end
    end
    return 0
end

function BookeenOmap_PowerD:frontlightIntensityHW()
    local f = io.open("/sys/class/leds/frontlight/brightness", "r")
    if not f then return 0 end
    local v = tonumber(f:read("*l"))
    f:close()
    return v or 0
end

function BookeenOmap_PowerD:setIntensityHW(intensity)
    local f = io.open("/sys/class/leds/frontlight/brightness", "w")
    if f then
        f:write(tostring(intensity))
        f:close()
    end
    self:_decideFrontlightState()
end

function BookeenOmap_PowerD:getCapacityHW()
    local raw = madc_read(12) -- VBAT
    if raw then
        return mv_to_pct(madc_raw_to_mv(raw, 1, 4))
    end
    return nil
end

function BookeenOmap_PowerD:isChargingHW()
    local raw = madc_read(8) -- VBUS
    -- VBUS ~ 0 when unplugged; >100 (raw) means USB/charger present
    return raw ~= nil and raw > 100
end

return isOmap3611() and BookeenOmap_PowerD or Bookeen_PowerD
