describe("input module", function()
    local Input
    local ffi, C
    setup(function()
        require("commonrequire")
        ffi = require("ffi")
        C = ffi.C
        require("ffi/linux_input_h")
        Input = require("device").input
    end)

    describe("handleTouchEvPhoenix", function()
--[[
-- a touch looks something like this (from H2Ov1)
Event: time 1510346968.993890, type 3 (EV_ABS), code 57 (ABS_MT_TRACKING_ID), value 1
Event: time 1510346968.994362, type 3 (EV_ABS), code 48 (ABS_MT_TOUCH_MAJOR), value 1
Event: time 1510346968.994384, type 3 (EV_ABS), code 50 (ABS_MT_WIDTH_MAJOR), value 1
Event: time 1510346968.994399, type 3 (EV_ABS), code 53 (ABS_MT_POSITION_X), value 1012
Event: time 1510346968.994409, type 3 (EV_ABS), code 54 (ABS_MT_POSITION_Y), value 914
Event: time 1510346968.994420, ++++++++++++++ SYN_MT_REPORT ++++++++++++
Event: time 1510346968.994429, -------------- SYN_REPORT ------------
Event: time 1510346969.057898, type 3 (EV_ABS), code 57 (ABS_MT_TRACKING_ID), value 1
Event: time 1510346969.058251, type 3 (EV_ABS), code 48 (ABS_MT_TOUCH_MAJOR), value 1
Event: time 1510346969.058417, type 3 (EV_ABS), code 50 (ABS_MT_WIDTH_MAJOR), value 1
Event: time 1510346969.058436, type 3 (EV_ABS), code 53 (ABS_MT_POSITION_X), value 1012
Event: time 1510346969.058446, type 3 (EV_ABS), code 54 (ABS_MT_POSITION_Y), value 915
Event: time 1510346969.058456, ++++++++++++++ SYN_MT_REPORT ++++++++++++
Event: time 1510346969.058464, -------------- SYN_REPORT ------------
Event: time 1510346969.066903, type 3 (EV_ABS), code 57 (ABS_MT_TRACKING_ID), value 1
Event: time 1510346969.067102, type 3 (EV_ABS), code 48 (ABS_MT_TOUCH_MAJOR), value 1
Event: time 1510346969.067260, type 3 (EV_ABS), code 50 (ABS_MT_WIDTH_MAJOR), value 1
Event: time 1510346969.067415, type 3 (EV_ABS), code 53 (ABS_MT_POSITION_X), value 1010
Event: time 1510346969.067433, type 3 (EV_ABS), code 54 (ABS_MT_POSITION_Y), value 918
Event: time 1510346969.067443, ++++++++++++++ SYN_MT_REPORT ++++++++++++
Event: time 1510346969.067451, -------------- SYN_REPORT ------------
Event: time 1510346969.076230, type 3 (EV_ABS), code 57 (ABS_MT_TRACKING_ID), value 1
Event: time 1510346969.076549, type 3 (EV_ABS), code 48 (ABS_MT_TOUCH_MAJOR), value 0
Event: time 1510346969.076714, type 3 (EV_ABS), code 50 (ABS_MT_WIDTH_MAJOR), value 0
Event: time 1510346969.076869, type 3 (EV_ABS), code 53 (ABS_MT_POSITION_X), value 1010
Event: time 1510346969.076887, type 3 (EV_ABS), code 54 (ABS_MT_POSITION_Y), value 918
Event: time 1510346969.076898, ++++++++++++++ SYN_MT_REPORT ++++++++++++
Event: time 1510346969.076908, -------------- SYN_REPORT ------------
]]
        it("should set cur_slot correctly", function()
            local ev
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_TRACKING_ID,
                value = 1,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(1, Input.cur_slot)
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_TOUCH_MAJOR,
                value = 1,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(1, Input.cur_slot)
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_WIDTH_MAJOR,
                value = 1,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(1, Input.cur_slot)
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_POSITION_X,
                value = 1012,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(1, Input.cur_slot)
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_POSITION_Y,
                value = 914,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(1, Input.cur_slot)

            -- EV_SYN
            -- depends on gesture_detector
            --[[
            ev = {
                type = C.EV_SYN,
                code = C.SYN_REPORT,
                value = 0,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(1, Input.cur_slot)
            ]]

            -- this value=2 stuff doesn't happen IRL, just testing logic
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_TRACKING_ID,
                value = 2,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(2, Input.cur_slot)
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_TOUCH_MAJOR,
                value = 2,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(2, Input.cur_slot)
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_WIDTH_MAJOR,
                value = 2,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(2, Input.cur_slot)
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_POSITION_X,
                value = 1012,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(2, Input.cur_slot)
            ev = {
                type = C.EV_ABS,
                code = C.ABS_MT_POSITION_Y,
                value = 914,
            }
            Input:handleTouchEvPhoenix(ev)
            assert.is_equal(2, Input.cur_slot)
        end)
    end)

    describe("stylus callback routing", function()
        local function withInputState(overrides, callback)
            local keys = {}
            local old_state = {}
            for key, value in pairs(overrides) do
                table.insert(keys, key)
                old_state[key] = Input[key]
                Input[key] = value
            end

            local ok, err = pcall(callback)

            for _, key in ipairs(keys) do
                Input[key] = old_state[key]
            end

            if not ok then
                error(err)
            end
        end

        it("routes stylus slots before gesture detection and removes dominated slots", function()
            local old_callback = Input.stylus_callback
            local old_slots = Input.MTSlots

            local calls = {}
            Input.MTSlots = {
                { slot = Input.pen_slot, id = 7, x = 10, y = 20, tool = Input.TOOL_TYPE_PEN },
                { slot = Input.main_finger_slot, id = 8, x = 30, y = 40, tool = Input.TOOL_TYPE_FINGER },
            }

            Input:registerStylusCallback(function(_, slot)
                table.insert(calls, slot)
                return true
            end)

            Input:routeStylusEvents()

            assert.is_equal(1, #calls)
            assert.is_equal(Input.pen_slot, calls[1].slot)
            assert.is_equal(1, #Input.MTSlots)
            assert.is_equal(Input.main_finger_slot, Input.MTSlots[1].slot)

            Input.stylus_callback = old_callback
            Input.MTSlots = old_slots
        end)

        it("does not turn SDL pen side buttons into eraser tool selectors", function()
            local old_device = Input.device
            local old_event_map = Input.event_map
            local old_eraser_active = Input.stylus_eraser_active

            Input.device = { isSDL = function() return true end }
            Input.event_map = {}
            Input.stylus_eraser_active = nil

            Input:handleKeyBoardEv({
                type = C.EV_KEY,
                code = C.BTN_STYLUS,
                value = 1,
            })

            assert.is_nil(Input.stylus_eraser_active)

            Input.device = old_device
            Input.event_map = old_event_map
            Input.stylus_eraser_active = old_eraser_active
        end)

        it("ignores pen tool key events without a stylus tool protocol", function()
            withInputState({
                active_slots = {},
                cur_slot = Input.main_finger_slot,
                device = { isSDL = function() return false end },
                event_map = {},
                ev_slots = {
                    [Input.main_finger_slot] = { slot = Input.main_finger_slot },
                },
                MTSlots = {},
                wacom_protocol = false,
            }, function()
                Input:handleKeyBoardEv({
                    type = C.EV_KEY,
                    code = C.BTN_TOOL_PEN,
                    value = 1,
                })

                assert.is_nil(Input.ev_slots[Input.pen_slot])
                assert.is_equal(Input.main_finger_slot, Input.cur_slot)
            end)
        end)

        it("accepts pen tool key events from SDL", function()
            withInputState({
                active_slots = {},
                cur_slot = Input.main_finger_slot,
                device = { isSDL = function() return true end },
                event_map = {},
                ev_slots = {
                    [Input.main_finger_slot] = { slot = Input.main_finger_slot },
                },
                MTSlots = {},
                wacom_protocol = false,
            }, function()
                Input:handleKeyBoardEv({
                    type = C.EV_KEY,
                    code = C.BTN_TOOL_RUBBER,
                    value = 1,
                })

                assert.is_equal(Input.pen_slot, Input.cur_slot)
                assert.is_equal(Input.TOOL_TYPE_ERASER, Input.ev_slots[Input.pen_slot].tool)

                Input:handleKeyBoardEv({
                    type = C.EV_KEY,
                    code = C.BTN_TOOL_RUBBER,
                    value = 0,
                })

                assert.is_equal(Input.main_finger_slot, Input.cur_slot)
                assert.is_equal(Input.TOOL_TYPE_FINGER, Input.ev_slots[Input.pen_slot].tool)
            end)
        end)
    end)

    describe("keyboard rotation", function()
        local function withInputState(overrides, callback)
            local old_state = {}
            for key, value in pairs(overrides) do
                old_state[key] = Input[key]
                Input[key] = value
            end

            local ok, err = pcall(callback)

            for key, value in pairs(old_state) do
                Input[key] = value
            end
            if not ok then error(err) end
        end

        it("does not rotate directional keys from an exempt input fd", function()
            withInputState({
                device = {
                    isSDL = function() return false end,
                    screen = { getRotationMode = function() return C.DEVICE_ROTATED_UPSIDE_DOWN end },
                },
                event_map = { [103] = "Up" },
                event_map_adapter = {},
                hw_text_layout = nil,
                rotation_map = {
                    [C.DEVICE_ROTATED_UPSIDE_DOWN] = { Up = "Down" },
                },
                rotation_ignored_fds = { [42] = true },
            }, function()
                local event = Input:handleKeyBoardEv({ code = 103, value = 1, fd = 42 })
                assert.are.equal("Up", event.args[1].key)
            end)
        end)

        it("continues to rotate directional keys from other devices", function()
            withInputState({
                device = {
                    isSDL = function() return false end,
                    screen = { getRotationMode = function() return C.DEVICE_ROTATED_UPSIDE_DOWN end },
                },
                event_map = { [103] = "Up" },
                event_map_adapter = {},
                hw_text_layout = nil,
                rotation_map = {
                    [C.DEVICE_ROTATED_UPSIDE_DOWN] = { Up = "Down" },
                },
                rotation_ignored_fds = { [42] = true },
            }, function()
                local event = Input:handleKeyBoardEv({ code = 103, value = 1, fd = 41 })
                assert.are.equal("Down", event.args[1].key)
            end)
        end)
    end)

    describe("per-fd keyboard event maps", function()
        local function withState(overrides, callback)
            local old = {}
            for k, v in pairs(overrides) do old[k] = Input[k]; Input[k] = v end
            local ok, err = pcall(callback)
            for k, v in pairs(old) do Input[k] = v end
            if not ok then error(err) end
        end
        local function state(extra)
            local s = {
                device = {
                    isSDL = function() return false end,
                    screen = { getRotationMode = function() return C.DEVICE_ROTATED_UPRIGHT end },
                },
                event_map = { [105] = "LPgBack" },
                event_map_adapter = {},
                hw_text_layout = nil,
                rotation_map = { [C.DEVICE_ROTATED_UPRIGHT] = {} },
                rotation_ignored_fds = {},
                fd_event_maps = { [42] = { [105] = "Left", [30] = "A" } },
            }
            for k, v in pairs(extra or {}) do s[k] = v end
            return s
        end

        it("uses the fd specific map for events from that fd", function()
            withState(state(), function()
                local event = Input:handleKeyBoardEv({ code = 105, value = 1, fd = 42 })
                assert.are.equal("Left", event.args[1].key)
            end)
        end)

        it("keeps the device map for events from other fds", function()
            withState(state(), function()
                local event = Input:handleKeyBoardEv({ code = 105, value = 1, fd = 41 })
                assert.are.equal("LPgBack", event.args[1].key)
            end)
        end)

        it("ignores keys unknown to the fd map even if the device map knows them", function()
            withState(state({ fd_event_maps = { [42] = { [30] = "A" } } }), function()
                assert.is_nil(Input:handleKeyBoardEv({ code = 105, value = 1, fd = 42 }))
            end)
        end)

        it("does not map keyboard-only keys from other fds", function()
            withState(state(), function()
                assert.is_nil(Input:handleKeyBoardEv({ code = 30, value = 1, fd = 41 }))
            end)
        end)

        it("resolves power management keys through the fd map", function()
            withState(state({
                event_map = { [200] = "Suspend" },
                fd_event_maps = { [42] = { [200] = "A" } },
            }), function()
                assert.is_nil(Input:handlePowerManagementOnlyEv({ code = 200, value = 1, fd = 42 }))
                assert.are.equal("Suspend", Input:handlePowerManagementOnlyEv({ code = 200, value = 1, fd = 41 }))
            end)
        end)
    end)

end)
