local Bookeen_PowerD = require("device/bookeen/powerd")

-- OMAP3611 (CYBOY3F-BK) power management.
--
-- There is no /bin/frontlight helper: the frontlight brightness is
-- /sys/class/leds/frontlight/brightness (0..255).
-- There is no power_supply class either: battery and charging come from the
-- TWL4030 MADC through /dev/twl4030-madc (TWL4030_MADC_IOCX_ADC_RAW_READ,
-- ioctl 0x6000). Channel 12 = VBAT (divider 1/4), channel 8 = VBUS
-- (divider 3/14); 10-bit ADC, 1.5 V reference.

local ffi = require("ffi")
local C = ffi.C
require("ffi/posix_h") -- open(), ioctl()

ffi.cdef[[
struct twl4030_madc_user_parms {
    int channel;
    int average;
    int status;
    unsigned short result;
};
]]

local BookeenOmap_PowerD = Bookeen_PowerD:extend{}

local madc_fd = nil

local function madc_read(channel)
    if not madc_fd then
        madc_fd = C.open("/dev/twl4030-madc", 2) -- O_RDWR
        if not madc_fd or madc_fd < 0 then
            madc_fd = nil
            return nil
        end
    end
    local parms = ffi.new("struct twl4030_madc_user_parms")
    parms.channel = channel
    parms.average = 1
    if C.ioctl(madc_fd, 0x6000, parms) ~= 0 or parms.status ~= 0 then
        return nil
    end
    return parms.result
end

-- raw 10-bit value -> millivolts (1.5 V reference, divider ratio applied)
local function madc_raw_to_mv(raw, num, den)
    -- voltage at pin (mV) = raw * 1500 / 1023; input = pin * den / num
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
    -- Callers expect a number: keep the last known capacity on a failed read.
    return self.batt_capacity or 0
end

function BookeenOmap_PowerD:isChargingHW()
    -- USB VBUS presence: the MUSb gadget reports it as text in sysfs
    -- ("Vbus on, ..." when a cable/charger is attached, "Vbus off, ..." else).
    local f = io.open("/sys/devices/platform/musb_hdrc/vbus", "r")
    if f then
        local s = f:read("*a") or ""
        f:close()
        if s:find("Vbus on", 1, true) then return true end
        if s:find("Vbus off", 1, true) then return false end
    end
    -- Fallback: VBUS on MADC channel 8 (divider 3/14). Unplugged it reads as
    -- noise (<150); a real 5 V cable lands around 700.
    local raw = madc_read(8)
    return raw ~= nil and raw > 300
end

return BookeenOmap_PowerD
