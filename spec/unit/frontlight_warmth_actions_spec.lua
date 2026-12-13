describe("Frontlight warmth actions", function()
    local listener, powerd, level

    local function init(max, min)
        local device = {
            hasFrontlight = function() return true end,
            hasNaturalLight = function() return true end,
            getPowerDevice = function() return powerd end,
            hasGSensor = function() return false end,
            isAlwaysFullscreen = function() return true end,
            isEmulator = function() return false end,
            screen = { getHeight = function() return 1448 end },
        }
        local modules = {
            device = device,
            bit = require("bit"),
            dbg = { guard = function() end },
            logger = { dbg = function() end },
            gettext = function(text) return text end,
            ["ffi/util"] = {},
            ["ui/event"] = {},
            ["ui/time"] = { s = function(seconds) return seconds end },
            ["ui/uimanager"] = {},
            ["ui/widget/notification"] = {},
        }
        local function loadModule(path)
            local chunk = assert(loadfile("frontend/" .. path .. ".lua"))
            setfenv(chunk, setmetatable({
                require = function(name) return assert(modules[name], "Unexpected dependency: " .. name) end,
            }, { __index = _G }))
            return chunk()
        end
        modules.optmath = loadModule("optmath")
        modules["ui/widget/eventlistener"] = loadModule("ui/widget/eventlistener")
        powerd = loadModule("device/generic/powerd"):new{
            device = device,
            fl_warmth_min = min or 0,
            fl_warmth_max = max,
            setWarmthHW = function(_, value) level = value end,
        }
        level = nil
        listener = loadModule("device/devicelistener")
        listener.onShowWarmth = function() end
    end

    for _, max in ipairs{ 10, 24, 100, 255 } do
        it("reaches both ends of the 0–" .. max .. " range", function()
            init(max)
            listener:onIncreaseFlWarmth(max + 1)
            assert.are.equal(max, level)
            listener:onDecreaseFlWarmth(max + 1)
            assert.are.equal(0, level)
        end)
    end

    it("keeps increasing above 100 native steps, even for a short swipe", function()
        init(255)
        listener:onSetFlWarmth(204)
        assert.are.equal(204, level)
        listener:onIncreaseFlWarmth{ ges = "swipe", direction = "north", distance = 10 }
        assert.are.equal(81, powerd:frontlightWarmth())
        listener:onDecreaseFlWarmth(1)
        assert.are.equal(80, powerd:frontlightWarmth())
    end)

    it("respects a nonzero hardware minimum", function()
        init(24, 2)
        listener:onSetFlWarmth(0)
        assert.are.equal(2, level)
    end)
end)
