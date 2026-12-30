describe("Frontlight warmth actions", function()
    local Device, DeviceListener, PowerD
    local listener, powerd, level

    setup(function()
        require("commonrequire")
        Device = require("device")
        DeviceListener = require("device/devicelistener")
        PowerD = require("device/generic/powerd"):new{}
    end)

    local function init(max, min)
        powerd = PowerD:new{
            device = Device,
            fl_warmth_min = min or 0,
            fl_warmth_max = max,
            setWarmthHW = function(_, value) level = value end,
        }
        level = nil
        stub(Device, "getPowerDevice", function() return powerd end)
        listener = DeviceListener:extend{}
        stub(listener, "onShowWarmth")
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
        listener:onIncreaseFlWarmth{ ges = "swipe", direction = "north", distance = 1 }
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
