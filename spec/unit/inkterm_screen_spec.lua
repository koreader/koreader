describe("InkTerm screen", function()
    local Blitbuffer, Device, Event, InkTermScreen, Key, Keys, Screen, UIManager, View
    local screen, pty

    setup(function()
        require("commonrequire")
        package.path = "plugins/inkterm.koplugin/?.lua;" .. package.path
        Blitbuffer = require("ffi/blitbuffer")
        Device = require("device")
        Event = require("ui/event")
        Key = require("device/key")
        UIManager = require("ui/uimanager")
        Screen = Device.screen
        Keys = require("inkterm_keys")
        View = require("inkterm_view")
        InkTermScreen = require("inkterm_screen")
    end)

    -- A shell that records what it is sent and says what it is told to.
    local function fakePty()
        return {
            written = {}, resized = {}, output = {}, closed = false,
            write = function(self, s) table.insert(self.written, s) end,
            read = function(self)
                if self.ended then return nil end
                local out = table.concat(self.output)
                self.output = {}
                return out
            end,
            resize = function(self, rows, cols) table.insert(self.resized, { rows, cols }) end,
            alive = function(self) return not self.closed end,
            close = function(self) self.closed = true end,
            sent = function(self)
                local s = table.concat(self.written)
                self.written = {}
                return s
            end,
        }
    end

    local function open(opts)
        pty = fakePty()
        opts = opts or {}
        opts.session = opts.session or { start = function() return pty end }
        if opts.show_keyboard == nil then opts.show_keyboard = false end
        screen = InkTermScreen:new(opts)
        UIManager:show(screen)
        return screen
    end

    local function closeAll()
        for i = #UIManager._window_stack, 1, -1 do
            UIManager:close(UIManager._window_stack[i].widget)
        end
        screen = nil
    end

    -- Darkest pixel in a rectangle of a blitbuffer (0 black .. 255 white).
    local function darkest(bb, x, y, w, h)
        local v = 255
        for yy = y, y + h - 1 do
            for xx = x, x + w - 1 do
                local a = bb:getPixel(xx, yy):getColor8().a
                if a < v then v = a end
            end
        end
        return v
    end

    local function rowY(r)
        return screen.pad_y + (r - 1) * screen.cell_h
    end

    before_each(function()
        G_reader_settings:delSetting("inkterm_font_size")
    end)

    after_each(function()
        closeAll()
    end)

    describe("layout", function()
        it("fills the screen with a grid and a key row", function()
            open()
            assert.are.equal(Screen:getWidth(), screen.width)
            assert.are.equal(Screen:getHeight(), screen.keyrow_y + screen.keyrow_h)
            local rows, cols = View.gridSize(screen.width - 2 * screen.pad_y, screen.grid_h - 2 * screen.pad_y,
                screen.cell_w, screen.cell_h)
            assert.are.equal(rows, screen.rows)
            assert.are.equal(cols, screen.cols)
            assert.are.equal(rows, screen.vt.rows)
            assert.are.equal(cols, screen.vt.cols)
            -- the grid does not run into the key row or off the right edge
            assert.is_true(rowY(screen.rows + 1) <= screen.keyrow_y)
            assert.is_true(screen.pad_x + screen.cols * screen.cell_w <= screen.width)
        end)

        it("gives every key of the key row a touch target of at least 9 mm", function()
            open()
            local nine_mm = math.floor(9 / 25.4 * Screen:getDPI() + 0.5)
            assert.are.equal(#Keys.ROW, #screen.row_slots)
            assert.is_true(screen.key_h >= nine_mm)
            for _, slot in ipairs(screen.row_slots) do
                assert.is_true(slot.w >= nine_mm, "key width " .. slot.w .. " < " .. nine_mm)
            end
        end)

        it("finds the key under a tap", function()
            open()
            for i, slot in ipairs(screen.row_slots) do
                local x = slot.x + math.floor(slot.w / 2)
                local y = screen.keyrow_y + (slot.row - 1) * screen.key_h + math.floor(screen.key_h / 2)
                assert.are.equal(Keys.ROW[i].id, screen:_rowKeyAt(x, y).id)
            end
            assert.is_nil(screen:_rowKeyAt(10, screen.keyrow_y - 1))
        end)

        it("uses a monospace cell that fits the font", function()
            open()
            assert.is_true(screen.cell_w > 0 and screen.cell_h > screen.cell_w)
            assert.is_true(screen.baseline > 0 and screen.baseline <= screen.cell_h)
        end)
    end)

    describe("the shell", function()
        it("is started with the size of the grid", function()
            local got
            open({ session = { start = function(rows, cols)
                got = { rows, cols }
                pty = fakePty()
                return pty
            end } })
            assert.are.same({ screen.rows, screen.cols }, got)
        end)

        it("shows what it prints", function()
            open()
            table.insert(pty.output, "hello\r\nworld")
            screen:_poll()
            assert.are.equal("hello", screen.vt:lineText(1))
            assert.are.equal("world", screen.vt:lineText(2))
        end)

        it("gets the terminal's answers to its questions", function()
            open()
            table.insert(pty.output, "\27[6n") -- where is the cursor?
            screen:_poll()
            assert.are.equal("\27[1;1R", pty:sent())
        end)

        it("is ended when the terminal closes", function()
            local closed_called = false
            open({ on_close = function() closed_called = true end })
            local p = pty
            screen:close()
            assert.is_true(p.closed)
            assert.is_true(closed_called)
            assert.is_false(UIManager:isWidgetShown(screen))
        end)

        it("really is ended (a real shell)", function()
            local Session = require("inkterm_session")
            open({
                session = Session,
                session_opts = { getenv = function(name)
                    if name == "KHOME_INKTERM_SHELL" then return "/bin/sh" end
                    if name == "KHOME_INKTERM_HOME" then return "/tmp" end
                end },
            })
            local pid = screen.pty.pid
            assert.is_truthy(pid)
            assert.are.equal(0, os.execute("kill -0 " .. pid .. " 2>/dev/null"))
            screen:close()
            assert.are_not.equal(0, os.execute("kill -0 " .. pid .. " 2>/dev/null"))
        end)

        it("asks what to do when it ends, and can start again", function()
            open()
            local first = pty
            first.ended = true
            screen:_poll()
            assert.is_true(first.closed)
            assert.is_nil(screen.pty)
            local box = UIManager:getTopmostVisibleWidget()
            assert.are_not.equal(screen, box)
            assert.are.equal("Start again", box.ok_text)
            assert.are.equal("Close", box.cancel_text)
            assert.is_false(box.dismissable)
            pty = fakePty()
            box.ok_callback()
            UIManager:close(box)
            assert.are.equal(pty, screen.pty)
            assert.are.equal(1, screen.vt.cur_r)
        end)

        it("closes from that question too", function()
            open()
            pty.ended = true
            screen:_poll()
            local box = UIManager:getTopmostVisibleWidget()
            local s = screen
            box.cancel_callback()
            UIManager:close(box)
            assert.is_true(s.closed)
            assert.is_false(UIManager:isWidgetShown(s))
        end)

        it("asks instead of crashing when no shell can be started", function()
            open({ session = { start = function() return nil, "no ptys left" end } })
            assert.is_nil(screen.pty)
            assert.is_true(screen.shell_ended)
            assert.has_no.errors(function()
                screen:addChars("x")
                screen:paintTo(Screen.bb, 0, 0)
            end)
        end)
    end)

    describe("as the keyboard's input box", function()
        it("sends typed characters, with Enter as a carriage return", function()
            open()
            screen:addChars("l")
            screen:addChars("s")
            screen:addChars("\n")
            assert.are.equal("ls\r", pty:sent())
        end)

        it("maps the keyboard's editing calls to keys", function()
            open()
            screen:delChar()
            assert.are.equal("\127", pty:sent())
            screen:leftChar()
            assert.are.equal("\27[D", pty:sent())
            screen:rightChar()
            assert.are.equal("\27[C", pty:sent())
            screen:upLine()
            assert.are.equal("\27[A", pty:sent())
            screen:downLine()
            assert.are.equal("\27[B", pty:sent())
            screen:goToStartOfLine()
            assert.are.equal("\27[H", pty:sent())
            screen:goToEndOfLine()
            assert.are.equal("\27[F", pty:sent())
            screen:delToStartOfLine()
            assert.are.equal("\21", pty:sent())
            screen:delWord()
            assert.are.equal("\23", pty:sent())
        end)

        it("honours application cursor mode", function()
            open()
            table.insert(pty.output, "\27[?1h")
            screen:_poll()
            screen:leftChar()
            screen:upLine()
            assert.are.equal("\27OD\27OA", pty:sent())
        end)

        it("is the input box of a real on-screen keyboard", function()
            open()
            assert.are.equal(screen, screen.keyboard.inputbox)
            screen.keyboard:addChar("a")
            screen.keyboard:delChar()
            screen.keyboard:leftChar()
            screen.keyboard:rightChar()
            screen.keyboard:upLine()
            screen.keyboard:downLine()
            screen.keyboard:goToStartOfLine()
            screen.keyboard:goToEndOfLine()
            screen.keyboard:delToStartOfLine()
            screen.keyboard:delWord()
            assert.are.equal("a\127\27[D\27[C\27[A\27[B\27[H\27[F\21\23", pty:sent())
            assert.has_no.errors(function()
                screen.keyboard:scrollUp()
                screen.keyboard:scrollDown()
                screen.keyboard:onSwitchingKeyboardLayout()
            end)
        end)
    end)

    describe("the key row", function()
        local function def(id)
            for _, d in ipairs(Keys.ROW) do
                if d.id == id then return d end
            end
        end

        it("sends Esc, Tab and the arrows", function()
            open()
            for _, id in ipairs({ "esc", "tab", "left", "up", "down", "right" }) do
                screen:pressRowKey(def(id))
            end
            assert.are.equal("\27\t\27[D\27[A\27[B\27[C", pty:sent())
        end)

        it("has a sticky Ctrl and a sticky Alt", function()
            open()
            screen:pressRowKey(def("ctrl"))
            assert.is_true(screen.keys.ctrl)
            assert.are.equal("", pty:sent())
            screen:addChars("c")
            assert.are.equal("\3", pty:sent())
            assert.is_false(screen.keys.ctrl)
            screen:pressRowKey(def("alt"))
            screen:addChars("b")
            assert.are.equal("\27b", pty:sent())
            screen:pressRowKey(def("ctrl"))
            screen:pressRowKey(def("left"))
            assert.are.equal("\27[1;5D", pty:sent())
        end)

        it("answers taps", function()
            open()
            local slot = screen.row_slots[2] -- Tab
            local pos = { x = slot.x + 5, y = screen.keyrow_y + 5 }
            assert.is_true(screen:onTap(nil, { pos = pos }))
            assert.are.equal("\t", pty:sent())
        end)

        it("toggles the on-screen keyboard", function()
            open()
            assert.is_false(screen.keyboard_shown)
            screen:pressRowKey(def("keyboard"))
            assert.is_true(screen.keyboard_shown)
            assert.is_true(UIManager:isWidgetShown(screen.keyboard))
            screen:pressRowKey(def("keyboard"))
            assert.is_false(screen.keyboard_shown)
            assert.is_false(UIManager:isWidgetShown(screen.keyboard))
        end)

        it("opens the menu", function()
            open()
            screen:pressRowKey(def("menu"))
            assert.are.equal(screen.menu, UIManager:getTopmostVisibleWidget())
            assert.is_true(screen.menu.modal)
        end)

        it("does not answer taps while a dialog is in front", function()
            open()
            screen:showMenu()
            local slot = screen.row_slots[2]
            assert.is_false(screen:onTap(nil, { pos = { x = slot.x + 5, y = screen.keyrow_y + 5 } }))
            assert.are.equal("", pty:sent())
        end)
    end)

    describe("the menu", function()
        local function press(text)
            for _, row in ipairs(screen.menu.buttons) do
                for _, button in ipairs(row) do
                    if button.text == text then
                        button.callback()
                        return
                    end
                end
            end
            error("no menu button: " .. text)
        end

        it("offers everything the brief asks for", function()
            open()
            screen:showMenu()
            local texts = {}
            for _, row in ipairs(screen.menu.buttons) do
                for _, button in ipairs(row) do
                    texts[button.text] = true
                    -- at least 9 mm high
                    assert.is_true(button.height >= math.floor(9 / 25.4 * Screen:getDPI() + 0.5))
                end
            end
            for _, text in ipairs({ "Page up", "Page down", "Home", "End", "F1", "F2", "F3", "F4", "F5", "F6",
                "F7", "F8", "F9", "F10", "F11", "F12", "Stop (Ctrl+C)", "End input (Ctrl+D)", "Pause (Ctrl+Z)",
                "Clear screen (Ctrl+L)", "Paste", "Smaller text", "Larger text", "Restart shell", "Close" }) do
                assert.is_true(texts[text], "missing: " .. text)
            end
        end)

        it("sends the navigation, function and control keys", function()
            open()
            local expected = {
                ["Page up"] = "\27[5~", ["Page down"] = "\27[6~", ["Home"] = "\27[H", ["End"] = "\27[F",
                ["F1"] = "\27OP", ["F5"] = "\27[15~", ["F12"] = "\27[24~",
                ["Stop (Ctrl+C)"] = "\3", ["End input (Ctrl+D)"] = "\4", ["Pause (Ctrl+Z)"] = "\26",
                ["Clear screen (Ctrl+L)"] = "\12",
            }
            for text, bytes in pairs(expected) do
                screen:showMenu()
                press(text)
                assert.are.equal(bytes, pty:sent(), text)
                assert.are.equal(screen, UIManager:getTopmostVisibleWidget()) -- the menu closed
            end
        end)

        -- The emulator's clipboard is the desktop's; give the tests their own.
        local real_get_clipboard
        local function clipboard(text)
            real_get_clipboard = real_get_clipboard or Device.input.getClipboardText
            Device.input.getClipboardText = function() return text end
        end
        after_each(function()
            if real_get_clipboard then
                Device.input.getClipboardText = real_get_clipboard
                real_get_clipboard = nil
            end
        end)

        it("pastes from the clipboard", function()
            open()
            clipboard("echo pasted\n")
            screen:showMenu()
            press("Paste")
            assert.are.equal("echo pasted\r", pty:sent())
            table.insert(pty.output, "\27[?2004h")
            screen:_poll()
            screen:paste()
            assert.are.equal("\27[200~echo pasted\r\27[201~", pty:sent())
        end)

        it("says so when there is nothing to paste", function()
            open()
            clipboard("")
            screen:paste()
            assert.are.equal("", pty:sent())
            local box = UIManager:getTopmostVisibleWidget()
            assert.are_not.equal(screen, box)
            assert.is_truthy(box.text:find("nothing to paste"))
        end)

        it("makes the text larger and smaller, and tells the shell the new size", function()
            open()
            local size, rows, cols = screen.font_size, screen.rows, screen.cols
            screen:showMenu()
            press("Larger text")
            screen:showMenu()
            press("Larger text")
            assert.are.equal(size + 2, screen.font_size)
            assert.are.equal(size + 2, G_reader_settings:readSetting("inkterm_font_size"))
            assert.is_true(screen.cols < cols)
            assert.is_true(screen.rows < rows)
            assert.are.same({ screen.rows, screen.cols }, pty.resized[#pty.resized])
            assert.are.equal(screen.rows, screen.vt.rows)
            assert.are.equal(screen.cols, screen.vt.cols)
            screen:showMenu()
            press("Smaller text")
            screen:showMenu()
            press("Smaller text")
            assert.are.equal(size, screen.font_size)
            assert.are.equal(cols, screen.cols)
            assert.are.equal(rows, screen.rows)
            assert.are.same({ rows, cols }, pty.resized[#pty.resized])
        end)

        it("remembers the text size for next time", function()
            open()
            screen:setFontSize(screen.font_size + 3)
            local size = screen.font_size
            closeAll()
            open()
            assert.are.equal(size, screen.font_size)
        end)

        it("stops at the smallest and largest text size", function()
            open()
            screen:setFontSize(1)
            assert.are.equal(View.FONT_MIN, screen.font_size)
            assert.is_false(screen:setFontSize(0))
            screen:setFontSize(1000)
            assert.are.equal(View.FONT_MAX, screen.font_size)
            assert.is_true(screen.rows >= View.MIN_ROWS and screen.cols >= View.MIN_COLS)
            assert.has_no.errors(function() screen:paintTo(Screen.bb, 0, 0) end)
        end)

        it("restarts the shell", function()
            open()
            local first = pty
            table.insert(pty.output, "old output")
            screen:_poll()
            pty = fakePty()
            screen:showMenu()
            press("Restart shell")
            assert.is_true(first.closed)
            assert.are.equal(pty, screen.pty)
            assert.are.equal("", screen.vt:lineText(1))
        end)

        it("closes the terminal", function()
            open()
            local s, p = screen, pty
            screen:showMenu()
            press("Close")
            assert.is_true(p.closed)
            assert.is_false(UIManager:isWidgetShown(s))
        end)
    end)

    describe("resizing", function()
        it("gives the grid the space the keyboard frees, and tells the shell", function()
            open()
            local rows, cols = screen.rows, screen.cols
            screen:showKeyboard()
            assert.is_true(screen.rows < rows)
            assert.are.equal(cols, screen.cols)
            assert.are.equal(screen.height - screen.keyboard.dimen.h, screen.keyrow_y + screen.keyrow_h)
            assert.are.same({ screen.rows, screen.cols }, pty.resized[#pty.resized])
            assert.are.equal(screen.rows, screen.vt.rows)
            screen:hideKeyboard()
            assert.are.equal(rows, screen.rows)
            assert.are.same({ rows, cols }, pty.resized[#pty.resized])
            assert.are.equal(rows, screen.vt.rows)
        end)

        it("opens with the keyboard by default", function()
            open({ show_keyboard = true })
            assert.is_true(screen.keyboard_shown)
            assert.is_true(UIManager:isWidgetShown(screen.keyboard))
            assert.are.equal(screen.keyboard, UIManager:getTopmostVisibleWidget())
            assert.are.equal(screen.height - screen.keyboard.dimen.h, screen.keyrow_y + screen.keyrow_h)
            -- the shell was started at that size: nothing to correct afterwards
            assert.are.equal(0, #pty.resized)
            assert.are.equal(screen.rows, screen.vt.rows)
        end)

        it("keeps the line being typed in view when the keyboard comes up", function()
            open()
            for i = 1, screen.rows + 5 do table.insert(pty.output, "line " .. i .. "\r\n") end
            table.insert(pty.output, "$ typing")
            screen:_poll()
            screen:showKeyboard()
            assert.are.equal("$ typing", screen.vt:lineText(screen.vt.cur_r))
            assert.is_true(screen.vt.cur_r <= screen.rows)
        end)
    end)

    describe("drawing", function()
        it("draws text where the cell is, in ink on paper", function()
            open()
            screen:_drawDirty()
            -- an empty screen is white except for the cursor block in the first cell
            assert.are.equal(0, darkest(screen.buf, screen.pad_x, rowY(1), screen.cell_w, screen.cell_h))
            assert.are.equal(255, darkest(screen.buf, screen.pad_x + screen.cell_w, rowY(1),
                screen.width - screen.pad_x - screen.cell_w, screen.cell_h))
            screen.vt:write("\27[3;5HM")
            screen:_drawDirty()
            local x = screen.pad_x + 4 * screen.cell_w
            assert.is_true(darkest(screen.buf, x, rowY(3), screen.cell_w, screen.cell_h) < 80)
            -- nothing left of it, nothing in the row above
            assert.are.equal(255, darkest(screen.buf, 0, rowY(3), x, screen.cell_h))
            assert.are.equal(255, darkest(screen.buf, 0, rowY(2), screen.width, screen.cell_h))
        end)

        it("redraws only the rows that changed", function()
            open()
            screen:_drawDirty()
            local drawn = {}
            local draw_row = screen._drawRow
            screen._drawRow = function(self, r)
                table.insert(drawn, r)
                return draw_row(self, r)
            end
            screen.vt:write("a")
            local region, count = screen:_drawDirty()
            assert.are.same({ 1 }, drawn)
            assert.are.equal(1, count)
            assert.are.equal(rowY(1), region.y)
            assert.are.equal(screen.cell_h, region.h)
            assert.are.equal(screen.width, region.w)

            drawn = {}
            screen.vt:write("\27[4;1Hb") -- the cursor leaves row 1 and types on row 4
            region, count = screen:_drawDirty()
            table.sort(drawn)
            assert.are.same({ 1, 4 }, drawn)
            assert.are.equal(2, count)
            assert.are.equal(rowY(1), region.y)
            assert.are.equal(4 * screen.cell_h, region.h)

            drawn = {}
            assert.is_nil(screen:_drawDirty())
            assert.are.same({}, drawn)
        end)

        it("leaves the other rows of the buffer untouched", function()
            open()
            screen.vt:write("\27[2;1Hsecond row\27[8;1H") -- and the cursor parked elsewhere
            screen:_drawDirty()
            local draw_row = screen._drawRow
            local before = darkest(screen.buf, 0, rowY(2), screen.width, screen.cell_h)
            assert.is_true(before < 80)
            -- wreck row 2 in the buffer; a change on row 5 must not repair it
            screen.buf:paintRect(0, rowY(2), screen.width, screen.cell_h, Blitbuffer.COLOR_WHITE)
            screen.vt:write("\27[5;1Hfifth\27[8;1H")
            screen:_drawDirty()
            assert.are.equal(255, darkest(screen.buf, 0, rowY(2), screen.width, screen.cell_h))
            assert.is_true(darkest(screen.buf, 0, rowY(5), screen.width, screen.cell_h) < 80)
            assert.are.equal(draw_row, screen._drawRow)
        end)

        it("shows the cursor as a block and moves it", function()
            open()
            screen.vt:write("ab")
            screen:_drawDirty()
            local function cell(c) return screen.pad_x + (c - 1) * screen.cell_w end
            -- the cursor is in column 3: a solid block
            local top_left = screen.buf:getPixel(cell(3), rowY(1)):getColor8().a
            assert.are.equal(0, top_left)
            screen.vt:write("\27[?25l") -- hidden
            screen:_drawDirty()
            assert.are.equal(255, darkest(screen.buf, cell(3), rowY(1), screen.cell_w, screen.cell_h))
            screen.vt:write("\27[?25h\27[1;1H") -- shown, on the "a"
            screen:_drawDirty()
            assert.are.equal(0, screen.buf:getPixel(cell(1), rowY(1)):getColor8().a)
        end)

        it("draws inverse video and coloured backgrounds as greys", function()
            open()
            screen.vt:write("\27[2;1H\27[7m  \27[0m\27[3;1H\27[44m  \27[0m\27[4;1H\27[43m  \27[0m\27[10;1H")
            screen:_drawDirty()
            local x = screen.pad_x + 2
            assert.are.equal(0, screen.buf:getPixel(x, rowY(2) + 2):getColor8().a)
            assert.are.equal(View.luminance(4), screen.buf:getPixel(x, rowY(3) + 2):getColor8().a)
            assert.are.equal(View.luminance(3), screen.buf:getPixel(x, rowY(4) + 2):getColor8().a)
        end)

        it("underlines", function()
            open()
            screen.vt:write("\27[2;1H\27[4m   \27[0m\27[10;1H")
            screen:_drawDirty()
            assert.are.equal(0, darkest(screen.buf, screen.pad_x, rowY(2), 3 * screen.cell_w, screen.cell_h))
            -- only a thin line, in the lower half of the cell
            assert.are.equal(255, darkest(screen.buf, screen.pad_x, rowY(2), 3 * screen.cell_w,
                math.floor(screen.cell_h / 2)))
        end)

        it("joins line-drawing characters across cells", function()
            open()
            screen.vt:write("\27[2;1H\27(0qqq\27(B\27[10;1H")
            screen:_drawDirty()
            local y = rowY(2) + math.floor(screen.cell_h / 2)
            local found
            for yy = y - 2, y + 2 do
                local solid = true
                for xx = screen.pad_x, screen.pad_x + 3 * screen.cell_w - 1 do
                    if screen.buf:getPixel(xx, yy):getColor8().a ~= 0 then solid = false break end
                end
                found = found or solid
            end
            assert.is_true(found)
        end)

        it("keeps glyphs from other fonts inside their row", function()
            open()
            screen.vt:write("\27[3;1H→ ✓ é € Ж 日本 😀 \239\191\189\27[10;1H")
            assert.has_no.errors(function() screen:_drawDirty() end)
            assert.is_true(darkest(screen.buf, 0, rowY(3), screen.width, screen.cell_h) < 80)
            assert.are.equal(255, darkest(screen.buf, 0, rowY(2), screen.width, screen.cell_h))
            assert.are.equal(255, darkest(screen.buf, 0, rowY(4), screen.width, screen.cell_h))
        end)

        it("paints itself and the key row onto the screen", function()
            open()
            screen.vt:write("hello")
            assert.has_no.errors(function() screen:paintTo(Screen.bb, 0, 0) end)
            assert.is_true(darkest(Screen.bb, 0, rowY(1), screen.width, screen.cell_h) < 80)
            -- key labels
            assert.is_true(darkest(Screen.bb, 0, screen.keyrow_y + 4, screen.width, screen.keyrow_h - 8) < 80)
        end)

        it("shows an armed sticky key inverted", function()
            open()
            screen:paintTo(Screen.bb, 0, 0)
            local slot = screen.row_slots[3] -- Ctrl
            local x, y = slot.x + 8, screen.keyrow_y + 10
            assert.are.equal(255, Screen.bb:getPixel(x, y):getColor8().a)
            screen.keys:toggle("ctrl")
            screen:paintTo(Screen.bb, 0, 0)
            assert.are.equal(0, Screen.bb:getPixel(x, y):getColor8().a)
        end)

        it("copies changed rows straight to the screen when nothing is in front", function()
            open()
            screen:paintTo(Screen.bb, 0, 0)
            table.insert(pty.output, "\27[6;1Hdirect")
            screen:_poll()
            screen:_poll() -- the burst is over: drawn
            assert.is_true(darkest(Screen.bb, 0, rowY(6), screen.width, screen.cell_h) < 80)
        end)
    end)

    describe("history", function()
        local function fill()
            open()
            for i = 1, 3 * screen.rows do table.insert(pty.output, "line " .. i .. "\r\n") end
            screen:_poll()
        end
        local function swipe(direction)
            return screen:onSwipe(nil, { direction = direction, pos = { x = 100, y = 100 } })
        end

        it("scrolls back a page with a swipe down and forward with a swipe up", function()
            fill()
            local page = screen.rows - 1
            assert.is_true(swipe("south"))
            assert.are.equal(page, screen.view.offset)
            swipe("south")
            assert.are.equal(2 * page, screen.view.offset)
            swipe("north")
            assert.are.equal(page, screen.view.offset)
            swipe("north")
            swipe("north")
            assert.are.equal(0, screen.view.offset)
        end)

        it("shows the earlier lines", function()
            fill()
            swipe("south")
            local top = screen.vt:lineText(1, screen.view:line(1))
            assert.are.equal("line " .. (3 * screen.rows - 2 * (screen.rows - 1) + 1), top)
        end)

        it("returns to the latest output when the user types", function()
            fill()
            swipe("south")
            screen:addChars("x")
            assert.are.equal(0, screen.view.offset)
        end)

        it("returns to the latest output with a tap on the text", function()
            fill()
            swipe("south")
            screen:onTap(nil, { pos = { x = 100, y = 100 } })
            assert.are.equal(0, screen.view.offset)
            assert.is_false(screen.keyboard_shown)
        end)

        it("scrolls by lines with a slow drag", function()
            fill()
            screen:onPan(nil, { start_pos = { x = 100, y = 100 }, relative = { x = 0, y = 5 * screen.cell_h + 3 } })
            screen:onPanRelease()
            assert.are.equal(5, screen.view.offset)
            screen:onPan(nil, { start_pos = { x = 100, y = 300 }, relative = { x = 0, y = -2 * screen.cell_h } })
            screen:onPanRelease()
            assert.are.equal(3, screen.view.offset)
        end)

        it("ignores swipes that start on the key row", function()
            fill()
            screen:onSwipe(nil, { direction = "south", pos = { x = 100, y = screen.keyrow_y + 5 } })
            assert.are.equal(0, screen.view.offset)
        end)

        it("sends Page Up and Page Down to a full-screen program instead", function()
            fill()
            table.insert(pty.output, "\27[?1049h")
            screen:_poll()
            pty:sent()
            swipe("south")
            assert.are.equal("\27[5~", pty:sent())
            swipe("north")
            assert.are.equal("\27[6~", pty:sent())
            assert.are.equal(0, screen.view.offset)
        end)

        it("says how far back the view is", function()
            fill()
            screen:_drawDirty()
            local w = math.floor(screen.width / 4)
            local before = darkest(screen.buf, screen.width - w, 0, w, screen.pad_y + 1)
            swipe("south")
            assert.is_true(before > 200)
            -- the note is white on black in the top right corner
            assert.are.equal(0, screen.buf:getPixel(screen.width - 2, 1):getColor8().a)
        end)
    end)

    describe("physical keys", function()
        local function press(name, mods)
            local held = { Ctrl = false, Alt = false, Shift = false }
            for k, v in pairs(mods or {}) do held[k] = v end
            return screen:onKeyPress(Key:new(name, held))
        end

        it("sends arrows, Enter, Backspace, Tab and Esc", function()
            open()
            for _, name in ipairs({ "Up", "Down", "Left", "Right", "Press", "Backspace", "Tab", "Back" }) do
                assert.is_true(press(name))
            end
            assert.are.equal("\27[A\27[B\27[D\27[C\r\127\t\27", pty:sent())
        end)

        it("sends Ctrl and Alt combinations", function()
            open()
            press("C", { Ctrl = true })
            press("D", { Ctrl = true })
            press("B", { Alt = true })
            press("Right", { Ctrl = true })
            assert.are.equal("\3\4\27b\27[1;5C", pty:sent())
        end)

        it("types text sent by the keyboard", function()
            open()
            assert.is_true(press("A")) -- the text follows as its own event
            assert.are.equal("", pty:sent())
            assert.is_true(screen:onTextInput("a"))
            assert.is_true(screen:onTextInput("é"))
            assert.are.equal("aé", pty:sent())
        end)

        it("does not type a character twice when Ctrl or Alt is held", function()
            open()
            local held = Device.input.modifiers
            local ctrl, alt = held.Ctrl, held.Alt
            held.Alt = true
            press("B", { Alt = true })
            screen:onTextInput("b")
            held.Alt = alt
            held.Ctrl = ctrl
            assert.are.equal("\27b", pty:sent())
        end)

        it("still reach the shell while the on-screen keyboard is shown", function()
            open()
            screen:showKeyboard()
            UIManager:sendEvent(Event:new("KeyPress", Key:new("Up", { Ctrl = false, Alt = false, Shift = false })))
            UIManager:sendEvent(Event:new("TextInput", "z"))
            assert.are.equal("\27[Az", pty:sent())
        end)

        it("leave keys alone that are not for a terminal", function()
            open()
            assert.is_false(press("Power"))
            assert.are.equal("", pty:sent())
        end)

        it("are not taken while a dialog is in front", function()
            open()
            screen:showMenu()
            assert.is_false(press("Up"))
            assert.is_false(screen:onTextInput("a"))
            assert.are.equal("", pty:sent())
        end)
    end)
end)
