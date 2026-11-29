-- InkTerm: the key row by touch (sticky Ctrl, arrows) and the menu.
--   tools/khome-tests/emu.sh -o /tmp/inkterm-shots -e KHOME_INKTERM_HOME=/tmp/inkterm-home \
--       tools/khome-tests/emu/inkterm_menu.lua
local UIManager = require("ui/uimanager")
for i = #UIManager._window_stack, 1, -1 do
    local widget = UIManager._window_stack[i].widget
    if widget ~= ui() then UIManager:close(widget) end
end
wait(0.3)
event("InkTermOpen")
wait(1.5)
local screen = assert(ui().inkterm:getScreen(), "the terminal did not open")

-- Where a key of the key row is, in screen pixels.
local function rowKey(id)
    local Keys = require("inkterm_keys")
    for i, def in ipairs(Keys.ROW) do
        if def.id == id then
            local slot = screen.row_slots[i]
            return slot.x + slot.w / 2, screen.keyrow_y + (slot.row - 1) * screen.key_h + screen.key_h / 2
        end
    end
    error("no such key: " .. id)
end
local function check(what, ok)
    print("khome-emu: " .. (ok and "ok   " or "FAIL ") .. what)
    if not ok then error(what) end
end

-- Type on the on-screen keyboard itself: "q" is the first key of the second row.
local kb = screen.keyboard
local q = kb.layout[2][1]
tap(q.dimen.x + q.dimen.w / 2, q.dimen.y + q.dimen.h / 2)
wait(0.5)
check("a tap on the on-screen keyboard reaches the shell", screen.vt:lineText(1):find("%$ q$") ~= nil)

-- Sticky Ctrl, then "c" from the keyboard: the shell gets Ctrl+C and shows a new prompt.
tap(rowKey("ctrl"))
check("Ctrl is armed after a tap", screen.keys.ctrl == true)
shot("inkterm-ctrl-armed")
screen:addChars("c")
wait(0.5)
check("Ctrl is released after the next key", screen.keys.ctrl == false)
check("the shell got Ctrl+C", screen.vt:lineText(1):find("%^C") ~= nil and screen.vt.cur_r == 2)

-- Arrow keys by touch: recall the previous command.
screen:addChars("echo first\n")
wait(0.5)
tap(rowKey("up"))
wait(0.5)
check("Up recalls the last command", screen.vt:lineText(screen.vt.cur_r):find("echo first$") ~= nil)
tap(rowKey("left"))
tap(rowKey("left"))
wait(0.3)
check("Left moves the cursor", screen.vt.cur_c == #screen.vt:lineText(screen.vt.cur_r) - 1)

tap(rowKey("menu"))
wait(0.5)
check("the menu is open", screen:_topState() == "covered")
shot("inkterm-menu")

-- Tap a button of the open menu: row and column as on screen.
local function menuButton(row, col)
    local button = screen.menu.buttontable.buttons_layout[row][col]
    tap(button.dimen.x + button.dimen.w / 2, button.dimen.y + button.dimen.h / 2)
    wait(0.5)
end

-- "Stop (Ctrl+C)" clears the half-edited line.
menuButton(4, 1)
check("the menu closed after a choice", screen:_topState() == "clear")
check("Stop sent Ctrl+C", screen.vt:lineText(screen.vt.cur_r - 1):find("%^C") ~= nil)

-- "Larger text", three times: fewer columns, and the shell is told.
local cols_before, size_before = screen.cols, screen.font_size
for _ = 1, 3 do
    tap(rowKey("menu"))
    wait(0.3)
    menuButton(7, 2)
end
check("the font grew", screen.font_size == size_before + 3)
check("a larger font gives fewer columns", screen.cols < cols_before)
screen:addChars("stty size\n")
wait(0.8)
local size_line = screen.vt:lineText(screen.vt.cur_r - 1)
check("the shell knows the new size (" .. size_line .. ")",
    size_line == screen.rows .. " " .. screen.cols)
shot("inkterm-larger-text")

-- "Close" ends the shell and returns to where we were.
local pid = screen.pty.pid
tap(rowKey("menu"))
wait(0.3)
menuButton(8, 2)
wait(0.5)
check("the terminal closed", ui().inkterm:getScreen() == nil)
check("the shell is gone", os.execute("kill -0 " .. pid .. " 2>/dev/null") ~= 0)
check("the keyboard is gone too", UIManager:getTopmostVisibleWidget() == ui())
shot("inkterm-closed")
