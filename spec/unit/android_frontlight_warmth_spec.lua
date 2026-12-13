describe("Android frontlight warmth", function()
    local android, brightness, warmth, warmth_max, saved_warmth, has_warmth
    local modules, PowerD, device

    local function loadModule(path)
        local chunk = assert(loadfile("frontend/" .. path .. ".lua"))
        setfenv(chunk, setmetatable({
            G_reader_settings = { readSetting = function() return saved_warmth end },
            require = function(name) return assert(modules[name], "Unexpected dependency: " .. name) end,
        }, { __index = _G }))
        return chunk()
    end

    local function newPowerD()
        return PowerD:new{ device = device }
    end

    before_each(function()
        brightness, warmth, warmth_max = 144, 90, 255
        saved_warmth, has_warmth = nil, true
        android = {
            getScreenMinBrightness = function() return 0 end,
            getScreenMaxBrightness = function() return 255 end,
            getScreenBrightness = function() return brightness end,
            setScreenBrightness = function(value) brightness = value end,
            getScreenMinWarmth = function() return 0 end,
            getScreenMaxWarmth = function() return warmth_max end,
            getScreenWarmth = function() return warmth end,
            setScreenWarmth = function(value) warmth = value end,
            enableFrontlightSwitch = function() end,
            hasStandaloneWarmth = function() return has_warmth end,
        }
        device = {
            hasFrontlight = function() return true end,
            hasNaturalLight = function() return has_warmth end,
        }
        modules = {
            android = android,
            bit = require("bit"),
            dbg = { guard = function() end },
            logger = { dbg = function() end },
            ["ui/event"] = {},
            ["ui/time"] = { s = function(seconds) return seconds end },
        }
        modules.optmath = loadModule("optmath")
        modules["device/generic/powerd"] = loadModule("device/generic/powerd")
        PowerD = loadModule("device/android/powerd")
        spy.on(android, "setScreenWarmth")
    end)

    it("reads the actual warmth as a percentage when starting or restarting", function()
        assert.are.equal(35, newPowerD():frontlightWarmth())
        warmth = 125
        assert.are.equal(49, newPowerD():frontlightWarmth())
        assert.spy(android.setScreenWarmth).was_not_called()
    end)

    it("restores the startup level on the first toggle without a saved setting", function()
        local powerd = newPowerD()
        assert.is_true(powerd:turnOffFrontlight())
        assert.are.equal(0, warmth)
        assert.is_true(powerd:turnOnFrontlight())
        assert.are.equal(90, warmth)
    end)

    it("restores the exact hardware level accepted by the dialog after toggling the light", function()
        local powerd = newPowerD()
        warmth = 125
        -- The dialog's OK path updates the cache after a hardware-only preview.
        powerd.fl_warmth = powerd:frontlightWarmthHW()
        assert.are.equal(49, powerd:frontlightWarmth())
        assert.spy(android.setScreenWarmth).was_not_called()

        assert.is_true(powerd:turnOffFrontlight())
        assert.are.equal(0, warmth)
        assert.is_true(powerd:turnOnFrontlight())
        assert.are.equal(125, warmth)

        -- 90/255 and 89/255 both round to 35%.
        warmth = 90
        powerd.fl_warmth = powerd:frontlightWarmthHW()
        assert.are.equal(35, powerd:frontlightWarmth())
        assert.is_true(powerd:turnOffFrontlight())
        assert.is_true(powerd:turnOnFrontlight())
        assert.are.equal(90, warmth)
    end)

    it("restores the latest level set through PowerD", function()
        warmth_max = 32
        warmth = 0
        local powerd = newPowerD()
        assert.are.equal(0, powerd:frontlightWarmth())
        assert.is_true(powerd:setWarmth(75))
        assert.are.equal(24, warmth)
        assert.is_true(powerd:turnOffFrontlight())
        assert.is_true(powerd:turnOnFrontlight())
        assert.are.equal(24, warmth)
    end)

    it("keeps valid saved percentages, including zero", function()
        saved_warmth = 100
        assert.are.equal(100, newPowerD():frontlightWarmth())
        assert.are.equal(255, warmth)
        saved_warmth = 0
        assert.are.equal(0, newPowerD():frontlightWarmth())
        assert.are.equal(0, warmth)
    end)

    it("ignores out-of-range saved values without writing to the hardware", function()
        saved_warmth = 22950
        assert.are.equal(35, newPowerD():frontlightWarmth())
        assert.are.equal(90, warmth)
        assert.spy(android.setScreenWarmth).was_not_called()
    end)

    it("does not access warmth on devices without warmth control", function()
        has_warmth = false
        android.getScreenWarmth = function() error("Warmth is unsupported") end
        local powerd = newPowerD()
        assert.is_true(powerd:turnOffFrontlight())
        assert.is_true(powerd:turnOnFrontlight())
        assert.spy(android.setScreenWarmth).was_not_called()
    end)
end)
