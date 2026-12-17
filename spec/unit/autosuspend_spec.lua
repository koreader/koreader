describe("AutoSuspend", function()
    setup(function()
        require("commonrequire")
        disable_plugins()
        require("document/canvascontext"):init(require("device"))
    end)

    describe("suspend", function()
        before_each(function()
            local Device = require("device")
            stub(Device, "isKobo")
            Device.isKobo.returns(true)
            Device.input.waitEvent = function() end
            local UIManager = require("ui/uimanager")
            stub(UIManager, "suspend")
            UIManager:setRunForeverMode()
            G_reader_settings:saveSetting("auto_suspend_timeout_seconds", 10)
            require("mock_time"):install()
            -- Reset UIManager:getTime()
            UIManager:handleInput()
        end)

        after_each(function()
            require("device").isKobo:revert()
            require("ui/uimanager").suspend:revert()
            G_reader_settings:delSetting("auto_suspend_timeout_seconds")
            require("mock_time"):uninstall()
        end)

        it("should be able to execute suspend when timing out", function()
            local mock_time = require("mock_time")
            local widget_class = dofile("plugins/autosuspend.koplugin/main.lua")
            local widget = widget_class:new() --luacheck: ignore
            local UIManager = require("ui/uimanager")
            mock_time:increase(5)
            UIManager:handleInput()
            assert.stub(UIManager.suspend).was.called(0)
            mock_time:increase(6)
            UIManager:handleInput()
            assert.stub(UIManager.suspend).was.called(1)
        end)

        it("should be able to deprecate last task", function()
            local mock_time = require("mock_time")
            local widget_class = dofile("plugins/autosuspend.koplugin/main.lua")
            local widget = widget_class:new()
            mock_time:increase(5)
            local UIManager = require("ui/uimanager")
            UIManager:handleInput()
            assert.stub(UIManager.suspend).was.called(0)
            widget:onInputEvent()
            widget:onSuspend()
            widget:onResume()
            mock_time:increase(6)
            UIManager:handleInput()
            assert.stub(UIManager.suspend).was.called(0)
            mock_time:increase(5)
            UIManager:handleInput()
            assert.stub(UIManager.suspend).was.called(1)
        end)
    end)

    describe("shutdown", function()
        --- @todo duplicate with above, elegant way to DRY?
        before_each(function()
            local Device = require("device")
            stub(Device, "isKobo")
            Device.isKobo.returns(true)
            stub(Device, "canPowerOff")
            Device.canPowerOff.returns(true)
            Device.input.waitEvent = function() end
            local UIManager = require("ui/uimanager")
            stub(UIManager, "poweroff_action")
            UIManager:setRunForeverMode()
            G_reader_settings:saveSetting("autoshutdown_timeout_seconds", 10)
            require("mock_time"):install()
            -- Reset UIManager:getTime()
            UIManager:handleInput()
        end)

        after_each(function()
            require("device").isKobo:revert()
            require("ui/uimanager").poweroff_action:revert()
            G_reader_settings:delSetting("autoshutdown_timeout_seconds")
            require("mock_time"):uninstall()
        end)

        it("should be able to execute suspend when timing out", function()
            local mock_time = require("mock_time")
            local widget_class = dofile("plugins/autosuspend.koplugin/main.lua")
            local widget = widget_class:new() --luacheck: ignore
            local UIManager = require("ui/uimanager")
            mock_time:increase(5)
            UIManager:handleInput()
            assert.stub(UIManager.poweroff_action).was.called(0)
            mock_time:increase(6)
            UIManager:handleInput()
            assert.stub(UIManager.poweroff_action).was.called(1)
        end)

        it("should be able to deprecate last task", function()
            local mock_time = require("mock_time")
            local widget_class = dofile("plugins/autosuspend.koplugin/main.lua")
            local widget = widget_class:new()
            mock_time:increase(5)
            local UIManager = require("ui/uimanager")
            UIManager:handleInput()
            assert.stub(UIManager.poweroff_action).was.called(0)
            widget:onInputEvent()
            widget:onSuspend()
            widget:onResume()
            mock_time:increase(6)
            UIManager:handleInput()
            assert.stub(UIManager.poweroff_action).was.called(0)
            mock_time:increase(5)
            UIManager:handleInput()
            assert.stub(UIManager.poweroff_action).was.called(1)
        end)
    end)

    describe("kindle t1 timeout", function()
        local Device, PowerD, PluginShare, UIManager, mock_time
        local is_charging, is_charged, orig_keepalive, widget

        before_each(function()
            Device = require("device")
            PowerD = Device:getPowerDevice()
            PluginShare = require("pluginshare")
            UIManager = require("ui/uimanager")
            mock_time = require("mock_time")

            is_charging = false
            is_charged = false
            orig_keepalive = PluginShare.keepalive
            PluginShare.keepalive = nil
            widget = nil

            Device.input.waitEvent = function() end
            stub(Device, "isKindle", function() return true end)
            stub(Device, "canSuspend", function() return true end)
            stub(Device, "hasSuspendAndResumeEvents", function() return true end)
            stub(PowerD, "resetT1Timeout")
            stub(PowerD, "isCharging", function() return is_charging end)
            stub(PowerD, "isCharged", function() return is_charged end)
            stub(UIManager, "scheduleIn")

            mock_time:install()
            UIManager:handleInput()
        end)

        after_each(function()
            if widget then
                widget:onCloseWidget()
                widget = nil
            end
            G_reader_settings:delSetting("auto_suspend_timeout_seconds")
            PluginShare.keepalive = orig_keepalive
            Device.isKindle:revert()
            Device.canSuspend:revert()
            Device.hasSuspendAndResumeEvents:revert()
            PowerD.resetT1Timeout:revert()
            PowerD.isCharging:revert()
            PowerD.isCharged:revert()
            UIManager.scheduleIn:revert()
            mock_time:uninstall()
        end)

        it("clamps non-positive t1 reset delay after overdue auto-suspend deadline", function()
            G_reader_settings:saveSetting("auto_suspend_timeout_seconds", 10)
            local widget_class = dofile("plugins/autosuspend.koplugin/main.lua")
            widget = widget_class:new()
            widget.last_t1_reset_time = UIManager:getElapsedTimeSinceBoot()
            PowerD.resetT1Timeout:clear()
            UIManager.scheduleIn:clear()

            mock_time:increase(245)
            widget:_schedule_kindle()

            assert.stub(PowerD.resetT1Timeout).was.called(0)
            assert.stub(UIManager.scheduleIn).was.called_with(UIManager, 240, widget.kindle_task)
        end)

        it("still resets t1 when auto-suspend deadline is in the future", function()
            G_reader_settings:saveSetting("auto_suspend_timeout_seconds", 900)
            local widget_class = dofile("plugins/autosuspend.koplugin/main.lua")
            widget = widget_class:new()
            widget.last_t1_reset_time = UIManager:getElapsedTimeSinceBoot()
            PowerD.resetT1Timeout:clear()
            UIManager.scheduleIn:clear()

            mock_time:increase(245)
            widget:_schedule_kindle()

            assert.stub(PowerD.resetT1Timeout).was.called(1)
            assert.stub(UIManager.scheduleIn).was.called_with(UIManager, 240, widget.kindle_task)
        end)

        it("preserves positive remaining t1 delay and early guards", function()
            G_reader_settings:saveSetting("auto_suspend_timeout_seconds", 900)
            local widget_class = dofile("plugins/autosuspend.koplugin/main.lua")
            widget = widget_class:new()
            widget.last_t1_reset_time = UIManager:getElapsedTimeSinceBoot()
            PowerD.resetT1Timeout:clear()
            UIManager.scheduleIn:clear()

            mock_time:increase(145)
            widget:_schedule_kindle()
            assert.stub(PowerD.resetT1Timeout).was.called(0)
            assert.stub(UIManager.scheduleIn).was.called_with(UIManager, 95, widget.kindle_task)

            UIManager.scheduleIn:clear()
            PluginShare.keepalive = true
            widget:_schedule_kindle()
            assert.stub(UIManager.scheduleIn).was.called(0)

            PluginShare.keepalive = nil
            is_charging = true
            widget:_schedule_kindle()
            assert.stub(UIManager.scheduleIn).was.called(0)
        end)
    end)
end)
