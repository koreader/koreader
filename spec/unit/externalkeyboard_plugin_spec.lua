describe("ExternalKeyboard plugin", function()
    local Device, UIManager, ExternalKeyboard, fake_input
    local saved, shown, broadcasts
    local keyboard_event_map

    local DEVICE_FIELDS = {
        "supportsExternalKeyboard", "hasKeyboard", "hasKeys", "hasFewKeys", "hasDPad",
        "useDPadAsActionKeys", "keyboard_layout", "setUseDPadAsActionKeys", "input",
        "hasOTGManagement", "getOTGRole", "setOTGRole",
    }

    local function loadPlugin()
        local chunk = assert(loadfile("plugins/externalkeyboard.koplugin/main.lua"))
        local plugin = chunk()
        plugin.keyboard_fds = {}
        plugin.connected_keyboards = 0
        plugin.original_device_values = nil
        plugin.keyboards_scanned = false
        plugin._broadcastConnected = function() broadcasts.connected = (broadcasts.connected or 0) + 1 end
        plugin._broadcastDisconnected = function() broadcasts.disconnected = (broadcasts.disconnected or 0) + 1 end
        return plugin
    end

    local function keyboard(path, fd, opts)
        opts = opts or {}
        return { event_fd = fd, event_path = path, name = opts.name or "kbd", has_dpad = opts.has_dpad or false }
    end

    setup(function()
        require("commonrequire")
        Device = require("device")
        UIManager = require("ui/uimanager")
        keyboard_event_map = dofile("plugins/externalkeyboard.koplugin/event_map_keyboard.lua")
    end)

    before_each(function()
        saved = {}
        for _, k in ipairs(DEVICE_FIELDS) do saved[k] = rawget(Device, k) end
        saved.show = UIManager.show
        saved.scheduleIn = UIManager.scheduleIn
        saved.screen_saver_mode = Device.screen_saver_mode

        shown, broadcasts = {}, {}
        UIManager.show = function(_, widget) table.insert(shown, widget) end
        UIManager.scheduleIn = function() end
        Device.screen_saver_mode = false

        local function no() return false end
        Device.supportsExternalKeyboard = function() return true end
        Device.hasKeyboard = no
        Device.hasKeys = no
        Device.hasFewKeys = function() return true end
        Device.hasDPad = no
        Device.useDPadAsActionKeys = no
        Device.keyboard_layout = "native"
        Device.setUseDPadAsActionKeys = function(self, v) self.dpad_action_keys_arg = v end

        fake_input = {
            event_map = { [105] = "LPgBack", [10000] = "IntoSS" },
            rotation_ignored_fds = {},
            fd_event_maps = {},
            hw_text_layout = "native_layout",
            opened = {},
            closed = {},
            reset_count = 0,
            fdopen = function(self, fd, path)
                if self.opened[path] then return nil end
                self.opened[path] = fd
                return fd
            end,
            close = function(self, path)
                table.insert(self.closed, path)
                self.opened[path] = nil
            end,
            resetModifierKeys = function(self) self.reset_count = self.reset_count + 1 end,
        }
        Device.input = fake_input

        -- The real InfoMessage needs a fully initialised UI; the plugin only passes it a table.
        saved.infomessage = package.loaded["ui/widget/infomessage"]
        package.loaded["ui/widget/infomessage"] = { new = function(_, args) return args end }
        ExternalKeyboard = loadPlugin()
    end)

    after_each(function()
        package.loaded["ui/widget/infomessage"] = saved.infomessage
        for k, v in pairs(saved) do
            if k == "show" or k == "scheduleIn" then
                UIManager[k] = v
            elseif k == "screen_saver_mode" then
                Device.screen_saver_mode = v
            elseif k ~= "infomessage" then -- restored above
                Device[k] = v
            end
        end
        -- Device fields that were previously nil must go back to nil.
        for _, k in ipairs(DEVICE_FIELDS) do
            if saved[k] == nil then Device[k] = nil end
        end
    end)

    describe("loading", function()
        it("is disabled when the device doesn't support external keyboards", function()
            Device.supportsExternalKeyboard = function() return false end
            local plugin = assert(loadfile("plugins/externalkeyboard.koplugin/main.lua"))()
            assert.is_true(plugin.disabled)
        end)
    end)

    describe("setupKeyboard", function()
        it("registers the fd and exempts it from rotation", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.are.equal(7, ExternalKeyboard.keyboard_fds["/dev/input/event5"])
            assert.is_true(fake_input.rotation_ignored_fds[7])
            assert.are.equal(1, ExternalKeyboard.connected_keyboards)
            assert.are.equal(1, fake_input.reset_count)
        end)

        it("installs a per-fd event map without touching the device event map", function()
            local device_map = fake_input.event_map
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))

            assert.are.equal(device_map, fake_input.event_map)
            assert.are.equal("LPgBack", fake_input.event_map[105])
            assert.is_nil(fake_input.event_map[30])

            local fd_map = fake_input.fd_event_maps[7]
            assert.is_table(fd_map)
            assert.are_not.equal(device_map, fd_map)
            -- Keyboard keys are layered over the device map.
            assert.are.equal("A", fd_map[30])
            for code, name in pairs(keyboard_event_map) do
                assert.are.equal(name, fd_map[code])
            end
            -- Synthetic events from the device map carry over.
            assert.are.equal("IntoSS", fd_map[10000])
        end)

        it("lets the keyboard map override colliding device keys only on its own fd", function()
            fake_input.event_map[30] = "RPgFwd"
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.are.equal("A", fake_input.fd_event_maps[7][30])
            assert.are.equal("RPgFwd", fake_input.event_map[30])
        end)

        it("gives each keyboard its own map", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event6", 8))
            assert.are_not.equal(fake_input.fd_event_maps[7], fake_input.fd_event_maps[8])
            assert.are.equal(2, ExternalKeyboard.connected_keyboards)
        end)

        it("turns on keyboard capabilities and a layout-backed hw_text_layout", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.is_true(Device.hasKeyboard())
            assert.is_true(Device.hasKeys())
            assert.is_false(Device.hasFewKeys())
            assert.are_not.equal("native_layout", fake_input.hw_text_layout)
            assert.are.equal("a", fake_input.hw_text_layout("A", {}))
            assert.are.equal("A", fake_input.hw_text_layout("A", { Shift = true }))
        end)

        it("only enables the D-pad if the keyboard has one", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.is_false(Device.hasDPad())
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event6", 8, { has_dpad = true }))
            assert.is_true(Device.hasDPad())
        end)

        it("snapshots native device values only once", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            local snapshot = ExternalKeyboard.original_device_values
            assert.are.equal("native_layout", snapshot.hw_text_layout)
            assert.are.equal("native", snapshot.keyboard_layout)
            assert.is_true(snapshot.hasFewKeys())
            assert.is_nil(snapshot.event_map)

            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event6", 8))
            assert.are.equal(snapshot, ExternalKeyboard.original_device_values)
        end)

        it("ignores an already known path", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.are.equal(1, ExternalKeyboard.connected_keyboards)
            assert.are.equal(1, fake_input.reset_count)
        end)

        it("shows the connected message only for the first keyboard", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.are.equal(1, #shown)
            assert.are.equal("Keyboard connected", shown[1].text)
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event6", 8))
            assert.are.equal(1, #shown)
        end)

        it("doesn't show the connected message in screensaver mode", function()
            Device.screen_saver_mode = true
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.are.equal(0, #shown)
        end)

        it("broadcasts that a keyboard was connected", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.are.equal(1, broadcasts.connected)
        end)

        it("reports an error when the device can't be opened", function()
            fake_input.fdopen = function() error("boom") end
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            assert.is_nil(ExternalKeyboard.keyboard_fds["/dev/input/event5"])
            assert.are.equal(0, ExternalKeyboard.connected_keyboards)
            assert.is_nil(fake_input.fd_event_maps[7])
            assert.is_nil(fake_input.rotation_ignored_fds[7])
            assert.are.equal(1, #shown)
            assert.truthy(shown[1].text:find("Error opening keyboard", 1, true))
            assert.is_nil(broadcasts.connected)
        end)
    end)

    describe("page-turn inversion", function()
        it("propagates runtime inversion to the keyboard's map", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            local fd_map = fake_input.fd_event_maps[7]
            assert.are.equal("RPgFwd", fd_map[109])
            assert.are.equal("LPgBack", fd_map[64])
            Device:invertButtons()
            assert.are.equal("RPgBack", fd_map[109])
            assert.are.equal("LPgFwd", fd_map[64])
            assert.are.equal("LPgFwd", fake_input.event_map[105])
            Device:invertButtons()
            assert.are.equal("RPgFwd", fd_map[109])
        end)

        it("only swaps the requested side", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            local fd_map = fake_input.fd_event_maps[7]
            Device:invertButtonsRight()
            assert.are.equal("RPgBack", fd_map[109])
            assert.are.equal("LPgBack", fd_map[64])
        end)

        it("applies saved inversion settings to a newly connected keyboard", function()
            local old = G_reader_settings:readSetting("input_invert_page_turn_keys")
            G_reader_settings:saveSetting("input_invert_page_turn_keys", true)
            fake_input.event_map[200] = "LPgBack" -- not in the keyboard map
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event5", 7))
            G_reader_settings:saveSetting("input_invert_page_turn_keys", old)
            local fd_map = fake_input.fd_event_maps[7]
            assert.are.equal("RPgBack", fd_map[109])
            assert.are.equal("RPgFwd", fd_map[104])
            -- The device-derived entries were already inverted and must not be swapped again.
            assert.are.equal("LPgBack", fd_map[200])
        end)
    end)

    describe("_onEvdevInputRemove", function()
        local path = "/dev/input/event-does-not-exist-5"

        before_each(function()
            ExternalKeyboard:setupKeyboard(keyboard(path, 7))
            shown = {}
        end)

        it("ignores unknown paths", function()
            ExternalKeyboard:_onEvdevInputRemove("/dev/input/event-does-not-exist-9")
            assert.are.equal(1, ExternalKeyboard.connected_keyboards)
            assert.are.same({}, fake_input.closed)
        end)

        it("does nothing if the device node is still present", function()
            local existing = "/dev/null"
            ExternalKeyboard:setupKeyboard(keyboard(existing, 9))
            ExternalKeyboard:_onEvdevInputRemove(existing)
            assert.are.equal(2, ExternalKeyboard.connected_keyboards)
            assert.is_table(fake_input.fd_event_maps[9])
            assert.is_true(fake_input.rotation_ignored_fds[9])
        end)

        it("clears all per-fd state", function()
            ExternalKeyboard:_onEvdevInputRemove(path)
            assert.is_nil(fake_input.fd_event_maps[7])
            assert.is_nil(fake_input.rotation_ignored_fds[7])
            assert.is_nil(ExternalKeyboard.keyboard_fds[path])
            assert.are.same({ path }, fake_input.closed)
            assert.are.equal(0, ExternalKeyboard.connected_keyboards)
            assert.are.equal(2, fake_input.reset_count)
        end)

        it("only clears the removed keyboard's state", function()
            ExternalKeyboard:setupKeyboard(keyboard("/dev/input/event-does-not-exist-6", 8))
            ExternalKeyboard:_onEvdevInputRemove(path)
            assert.is_nil(fake_input.fd_event_maps[7])
            assert.is_table(fake_input.fd_event_maps[8])
            assert.is_true(fake_input.rotation_ignored_fds[8])
            assert.are.equal(1, ExternalKeyboard.connected_keyboards)
            -- Native caps stay replaced while a keyboard remains.
            assert.is_true(Device.hasKeyboard())
            assert.is_not_nil(ExternalKeyboard.original_device_values)
        end)

        it("restores native device values after the last keyboard goes away", function()
            local device_map = fake_input.event_map
            ExternalKeyboard:_onEvdevInputRemove(path)
            assert.are.equal(device_map, fake_input.event_map)
            assert.are.equal("native_layout", fake_input.hw_text_layout)
            assert.are.equal("native", Device.keyboard_layout)
            assert.is_false(Device.hasKeyboard())
            assert.is_false(Device.hasKeys())
            assert.is_true(Device.hasFewKeys())
            assert.is_false(Device.hasDPad())
            assert.is_nil(ExternalKeyboard.original_device_values)
        end)

        it("shows a disconnect message and broadcasts once the last keyboard is gone", function()
            ExternalKeyboard:_onEvdevInputRemove(path)
            assert.are.equal(1, #shown)
            assert.are.equal("Keyboard disconnected", shown[1].text)
            assert.are.equal(1, broadcasts.disconnected)
        end)

        it("can reconnect after removal with a fresh map", function()
            ExternalKeyboard:_onEvdevInputRemove(path)
            ExternalKeyboard:setupKeyboard(keyboard(path, 11))
            assert.is_table(fake_input.fd_event_maps[11])
            assert.is_true(fake_input.rotation_ignored_fds[11])
            assert.is_true(Device.hasKeyboard())
            assert.are.equal(1, ExternalKeyboard.connected_keyboards)
        end)
    end)

    describe("hotplug scheduling", function()
        it("delays insert and remove handling", function()
            local calls = {}
            UIManager.scheduleIn = function(_, delay, func, ...)
                table.insert(calls, { delay = delay, func = func, args = { ... } })
            end
            ExternalKeyboard:onEvdevInputInsert("/dev/input/event5")
            ExternalKeyboard:onEvdevInputRemove("/dev/input/event5")
            assert.are.equal(2, #calls)
            assert.are.equal(0.5, calls[1].delay)
            assert.are.equal(ExternalKeyboard._onEvdevInputInsert, calls[1].func)
            assert.are.equal(0.5, calls[2].delay)
            assert.are.equal(ExternalKeyboard._onEvdevInputRemove, calls[2].func)
        end)
    end)

    describe("onExit", function()
        it("hands the OTG port back to the device role when in host mode", function()
            local role = "host"
            local set
            ExternalKeyboard.has_otg_role = true
            Device.getOTGRole = function() return role end
            Device.setOTGRole = function(_, r) set = r end
            ExternalKeyboard:onExit()
            assert.are.equal("device", set)
        end)

        it("leaves the role alone without OTG management", function()
            local set
            ExternalKeyboard.has_otg_role = false
            Device.setOTGRole = function(_, r) set = r end
            ExternalKeyboard:onExit()
            assert.is_nil(set)
        end)
    end)

    describe("menus", function()
        it("builds the layout menu from the shipped layouts", function()
            local items = ExternalKeyboard:getKeyboardLayoutMenu()
            assert.is_true(#items > 0)
            local found_us
            for _, item in ipairs(items) do
                assert.is_table(item.sub_item_table)
                for _, layout_item in ipairs(item.sub_item_table) do
                    assert.is_function(layout_item.callback)
                    assert.is_function(layout_item.checked_func)
                end
                if item.sub_item_table[1] then found_us = found_us or item end
            end
            assert.is_truthy(found_us)
        end)

        it("saves the chosen layout and marks it checked", function()
            local old = G_reader_settings:readSetting("external_keyboard_layout")
            local items = ExternalKeyboard:getKeyboardLayoutMenu()
            local target
            for _, item in ipairs(items) do
                for _, layout_item in ipairs(item.sub_item_table) do
                    target = target or layout_item
                end
            end
            target.callback()
            assert.is_true(target.checked_func())
            G_reader_settings:saveSetting("external_keyboard_layout", old)
        end)

        it("adds OTG entries only when OTG management is available", function()
            local menu = {}
            ExternalKeyboard.has_otg_role = false
            ExternalKeyboard:addToMainMenu(menu)
            assert.are.equal(2, #menu.external_keyboard.sub_item_table)

            menu = {}
            ExternalKeyboard.has_otg_role = true
            ExternalKeyboard:addToMainMenu(menu)
            assert.are.equal(4, #menu.external_keyboard.sub_item_table)
        end)
    end)
end)
