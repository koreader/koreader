describe("Android frontlight warmth", function()
    local android, brightness, warmth, warmth_max, has_warmth
    local PowerD, device

    setup(function()
        require("commonrequire")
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
        package.replace("android", android)
        PowerD = require("device/android/powerd")
        package.unload("android")
    end)

    teardown(function()
        package.unload("device/android/powerd")
    end)

    local function newPowerD()
        return PowerD:new{ device = device }
    end

    before_each(function()
        brightness, warmth, warmth_max = 144, 90, 255
        has_warmth = true
        spy.on(android, "setScreenWarmth")
    end)

    after_each(function()
        G_reader_settings:delSetting("frontlight_warmth")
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
        G_reader_settings:saveSetting("frontlight_warmth", 100)
        assert.are.equal(100, newPowerD():frontlightWarmth())
        assert.are.equal(255, warmth)
        G_reader_settings:saveSetting("frontlight_warmth", 0)
        assert.are.equal(0, newPowerD():frontlightWarmth())
        assert.are.equal(0, warmth)
    end)

    it("ignores out-of-range saved values without writing to the hardware", function()
        G_reader_settings:saveSetting("frontlight_warmth", 22950)
        assert.are.equal(35, newPowerD():frontlightWarmth())
        assert.are.equal(90, warmth)
        assert.spy(android.setScreenWarmth).was_not_called()
    end)

    it("does not access warmth on devices without warmth control", function()
        has_warmth = false
        spy.on(android, "getScreenWarmth")
        local powerd = newPowerD()
        assert.is_true(powerd:turnOffFrontlight())
        assert.is_true(powerd:turnOnFrontlight())
        assert.spy(android.getScreenWarmth).was_not_called()
        assert.spy(android.setScreenWarmth).was_not_called()
    end)
end)
