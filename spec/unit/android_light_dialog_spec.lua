describe("Android light dialog", function()
    local Device, android, powerd, uimgr
    local brightness, warmth, has_warmth, action
    local constants = { ALIGHTS_DIALOG_OPENED = 0, ALIGHTS_DIALOG_CANCEL = 1, ALIGHTS_DIALOG_OK = 2 }

    before_each(function()
        brightness, warmth, has_warmth = 204, 168, true
        action = constants.ALIGHTS_DIALOG_CANCEL
        android = {
            prop = { product = "test", version = "4.4.4", flavor = "test" },
            app = { activity = { sdkVersion = 19 }, config = {} },
            lib = { AConfiguration_getDensity = function() return 300 end },
            ota = {},
            isColorScreen = function() return false end,
            isWarmthDevice = function() return has_warmth end,
            isEink = function() return true end,
            getExternalStoragePath = function() return "/sdcard" end,
            getScreenBrightness = function() return brightness end,
            getScreenWarmth = function() return warmth end,
            setScreenBrightness = function(value) brightness = value end,
            setScreenWarmth = function(value) warmth = value end,
            LOGI = function() end,
            lights = {
                showDialog = function() brightness, warmth = 129, 97 end,
                dialogState = function() return action end,
            },
        }
        local modules = {
            android = android,
            ["ui/event"] = { new = function(_, name) return { name = name } end },
            ["ui/geometry"] = {},
            ["device/generic/device"] = { extend = function(_, value) return value end },
            ffi = { C = constants },
            ["ffi/util"] = { usleep = function() end },
            ["libs/libkoreader-lfs"] = {},
            logger = { dbg = function() end },
            util = {},
            gettext = function(text) return text end,
            ["device/thirdparty"] = { new = function(_, value) return value end },
        }
        -- Load the Android module without replacing the host device or package.loaded.
        local chunk = assert(loadfile("frontend/device/android/device.lua"))
        setfenv(chunk, setmetatable({
            require = function(name) return assert(modules[name], "Unexpected dependency: " .. name) end,
        }, { __index = _G }))
        Device = chunk()
        powerd = {
            -- Native preview bypasses PowerD; the cache may also predate external changes.
            fl_intensity = 10,
            fl_warmth = 20,
            frontlightIntensityHW = function() return brightness end,
            frontlightWarmthHW = function() return warmth end,
            _decideFrontlightState = function() end,
            setIntensityHW = function(_, value) brightness = value end,
            setWarmth = function() return false end,
        }
        Device.powerd = powerd
        uimgr = { broadcastEvent = function() end }
        Device:UIManagerReady(uimgr)
        spy.on(android, "setScreenBrightness")
        spy.on(android, "setScreenWarmth")
        spy.on(uimgr, "broadcastEvent")
    end)

    it("restores the native values on Cancel even when PowerD's cache is stale", function()
        Device:_showLightDialog()
        assert.are.equal(204, brightness)
        assert.are.equal(168, warmth)
        assert.spy(android.setScreenBrightness).was_called_with(204)
        assert.spy(android.setScreenWarmth).was_called_with(168)
        assert.spy(uimgr.broadcastEvent).was_not_called()
    end)

    it("restores zero brightness and warmth on Cancel", function()
        brightness, warmth = 0, 0
        Device:_showLightDialog()
        assert.are.equal(0, brightness)
        assert.are.equal(0, warmth)
        assert.spy(android.setScreenBrightness).was_called_with(0)
        assert.spy(android.setScreenWarmth).was_called_with(0)
    end)

    it("restores warmth when the native preview bypasses an otherwise current cache", function()
        powerd.fl_intensity = brightness
        powerd.fl_warmth = warmth
        Device:_showLightDialog()
        assert.are.equal(204, brightness)
        assert.are.equal(168, warmth)
    end)

    it("does not access warmth on devices without a warmth controller", function()
        has_warmth = false
        android.getScreenWarmth = function() error("Warmth is unsupported") end
        Device:_showLightDialog()
        assert.are.equal(204, brightness)
        assert.spy(android.setScreenWarmth).was_not_called()
    end)

    it("keeps the preview and updates PowerD on OK", function()
        action = constants.ALIGHTS_DIALOG_OK
        Device:_showLightDialog()
        assert.are.equal(129, brightness)
        assert.are.equal(97, warmth)
        assert.are.equal(129, powerd.fl_intensity)
        assert.are.equal(97, powerd.fl_warmth)
        assert.spy(android.setScreenBrightness).was_not_called()
        assert.spy(android.setScreenWarmth).was_not_called()
        assert.spy(uimgr.broadcastEvent).was_called_with(uimgr, { name = "FrontlightStateChanged" })
    end)

    it("waits for an open dialog before restoring the snapshot", function()
        local polls = 0
        android.lights.dialogState = function()
            polls = polls + 1
            return polls == 1 and constants.ALIGHTS_DIALOG_OPENED or constants.ALIGHTS_DIALOG_CANCEL
        end
        Device:_showLightDialog()
        assert.are.equal(2, polls)
        assert.are.equal(204, brightness)
        assert.are.equal(168, warmth)
    end)
end)
