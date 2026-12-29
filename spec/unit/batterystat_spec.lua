describe("BatteryState plugin tests", function()
    local MockTime, module, time
    local PowerD, getCapacityHW, isCharging
    local capacity, is_charging

    local stat = function() --luacheck: ignore
        return module:new():stat()
    end,

    setup(function()
        require("commonrequire")
        disable_plugins()
        require("document/canvascontext"):init(require("device"))
        time = require("ui/time")
        MockTime = require("mock_time")
        MockTime:install()
        PowerD = require("device"):getPowerDevice()
        getCapacityHW, isCharging = PowerD.getCapacityHW, PowerD.isCharging
        PowerD.getCapacityHW = function() return capacity end
        PowerD.isCharging = function() return is_charging end
    end)

    teardown(function()
        PowerD.getCapacityHW, PowerD.isCharging = getCapacityHW, isCharging
        MockTime:uninstall()
        require("document/canvascontext"):init(require("device"))
    end)

    before_each(function()
        capacity, is_charging = 50, false
        module = dofile("plugins/batterystat.koplugin/main.lua")
    end)

    it("should record charging time", function()
        local widget = stat()
        assert.is_false(widget.was_charging)
        assert.is_false(widget.was_suspending)
        widget:resetAll()
        capacity = 40
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(1), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)

        widget:onCharging()
        assert.is_true(widget.was_charging)
        assert.is_false(widget.was_suspending)
        capacity = 60
        MockTime:increase(1)
        widget:accumulate()
        -- Awake & discharging time should be kept until the device is unplugged.
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(1), widget.discharging.time)
        assert.are.equal(time.s(1), widget.charging.time)
        assert.are.equal(20, widget.charging.percentage)

        widget:onNotCharging()
        assert.is_false(widget.was_charging)
        assert.is_false(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        -- Awake & discharging time should be reset.
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(1), widget.discharging.time)
        assert.are.equal(time.s(1), widget.charging.time)

        capacity = 55
        MockTime:increase(1)
        widget:onCharging()
        assert.is_true(widget.was_charging)
        assert.is_false(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        -- The last charge should be kept until this one has charged something.
        assert.are.equal(time.s(1), widget.charging.time)
        assert.are.equal(20, widget.charging.percentage)
        capacity = 58
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(2), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(2), widget.discharging.time)
        assert.are.equal(time.s(2), widget.charging.time)
        assert.are.equal(3, widget.charging.percentage)
    end)

    it("should continue the last charge when plugged in again right after it", function()
        local widget = stat()
        widget:resetAll()
        capacity = 10
        MockTime:increase(1)
        widget:onCharging()
        capacity = 99
        MockTime:increase(100)
        widget:onNotCharging()
        MockTime:increase(1)
        widget:onCharging()
        MockTime:increase(1)
        widget:onNotCharging()
        assert.are.equal(89, widget.charging.percentage)
        assert.are.equal(time.s(100), widget.charging.time)

        capacity = 98
        MockTime:increase(1)
        widget:onCharging()
        capacity = 100
        MockTime:increase(1)
        widget:onNotCharging()
        assert.are.equal(90, widget.charging.percentage)
        assert.are.equal(time.s(101), widget.charging.time)
        assert.are.equal(0, widget.discharging.percentage)
        assert.are.equal(0, widget.discharging.time)
    end)

    it("should ignore being plugged in without charging", function()
        local widget = stat()
        widget:resetAll()
        capacity = 40
        MockTime:increase(10)
        widget:onCharging()
        capacity = 39
        MockTime:increase(1)
        widget:onNotCharging()
        assert.are.equal(10, widget.awake.percentage)
        assert.are.equal(time.s(10), widget.awake.time)
        assert.are.equal(10, widget.discharging.percentage)
        assert.are.equal(time.s(10), widget.discharging.time)
        assert.are.equal(0, widget.charging.percentage)
        assert.are.equal(0, widget.charging.time)
    end)

    describe("when KOReader is restarted", function()
        local turnOff = function()
            stat():onFlushSettings()
        end
        local turnOn = function()
            module = dofile("plugins/batterystat.koplugin/main.lua")
            return stat()
        end

        before_each(function()
            local widget = stat()
            widget:resetAll()
            capacity = 28
            MockTime:increase(10)
            widget:accumulate()
        end)

        after_each(function()
            stat().settings:purge()
        end)

        it("should continue the ongoing charge", function()
            is_charging = true
            stat():onCharging()
            capacity = 95
            MockTime:increase(100)
            turnOff()
            local widget = turnOn()
            assert.is_true(widget.was_charging)
            assert.are.equal(67, widget.charging.percentage)
            assert.are.equal(22, widget.discharging.percentage)
            capacity = 100
            MockTime:increase(50)
            widget:onNotCharging()
            assert.are.equal(72, widget.charging.percentage)
            assert.are.equal(time.s(150), widget.charging.time)
            assert.are.equal(0, widget.discharging.percentage)
        end)

        it("should notice that the device was charged in the meantime", function()
            turnOff()
            capacity = 80
            local widget = turnOn()
            assert.are.equal(0, widget.discharging.percentage)

            -- Plugged in before, unplugged after.
            capacity = 60
            MockTime:increase(10)
            is_charging = true
            widget:onCharging()
            turnOff()
            capacity = 100
            widget = turnOn()
            assert.are.equal(20, widget.discharging.percentage)
            is_charging = false
            widget:onNotCharging()
            assert.are.equal(0, widget.discharging.percentage)
        end)

        it("should notice that the device was used in the meantime", function()
            is_charging = true
            stat():onCharging()
            capacity = 100
            MockTime:increase(100)
            is_charging = false
            stat():onNotCharging()
            turnOff()
            capacity = 70
            local widget = turnOn()
            widget:onCharging()
            capacity = 90
            MockTime:increase(10)
            widget:accumulate()
            assert.are.equal(20, widget.charging.percentage)
            assert.are.equal(time.s(10), widget.charging.time)
        end)
    end)

    it("should record suspending time", function()
        local widget = stat()
        assert.is_false(widget.was_charging)
        assert.is_false(widget.was_suspending)
        widget:resetAll()
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(1), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)

        widget:onSuspend()
        assert.is_false(widget.was_charging)
        assert.is_true(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(time.s(1), widget.sleeping.time)
        assert.are.equal(time.s(2), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)

        widget:onResume()
        assert.is_false(widget.was_charging)
        assert.is_false(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(2), widget.awake.time)
        assert.are.equal(time.s(1), widget.sleeping.time)
        assert.are.equal(time.s(3), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)

        widget:onSuspend()
        assert.is_false(widget.was_charging)
        assert.is_true(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(2), widget.awake.time)
        assert.are.equal(time.s(2), widget.sleeping.time)
        assert.are.equal(time.s(4), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)
    end)

    it("should not swap the state when several charging events fired", function()
        local widget = stat()
        assert.is_false(widget.was_charging)
        assert.is_false(widget.was_suspending)
        widget:resetAll()
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(1), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)

        widget:onCharging()
        assert.is_true(widget.was_charging)
        assert.is_false(widget.was_suspending)
        capacity = 60
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(1), widget.discharging.time)
        assert.are.equal(time.s(1), widget.charging.time)

        widget:onCharging()
        assert.is_true(widget.was_charging)
        assert.is_false(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(1), widget.discharging.time)
        assert.are.equal(time.s(2), widget.charging.time)
    end)

    it("should not swap the state when several suspending events fired", function()
        local widget = stat()
        assert.is_false(widget.was_charging)
        assert.is_false(widget.was_suspending)
        widget:resetAll()
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(0, widget.sleeping.time)
        assert.are.equal(time.s(1), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)

        widget:onSuspend()
        assert.is_false(widget.was_charging)
        assert.is_true(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(time.s(1), widget.sleeping.time)
        assert.are.equal(time.s(2), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)

        widget:onSuspend()
        assert.is_false(widget.was_charging)
        assert.is_true(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(time.s(2), widget.sleeping.time)
        assert.are.equal(time.s(3), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)

        widget:onSuspend()
        assert.is_false(widget.was_charging)
        assert.is_true(widget.was_suspending)
        MockTime:increase(1)
        widget:accumulate()
        assert.are.equal(time.s(1), widget.awake.time)
        assert.are.equal(time.s(3), widget.sleeping.time)
        assert.are.equal(time.s(4), widget.discharging.time)
        assert.are.equal(0, widget.charging.time)
    end)
end)
