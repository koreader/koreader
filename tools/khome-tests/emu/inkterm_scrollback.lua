-- InkTerm: keyboard hidden, swipe to look back at earlier output, physical keys,
-- and what happens when the shell ends.
--   tools/khome-tests/emu.sh -o /tmp/inkterm-shots -e KHOME_INKTERM_HOME=/tmp/inkterm-home \
--       tools/khome-tests/emu/inkterm_scrollback.lua
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
for i = #UIManager._window_stack, 1, -1 do
    local widget = UIManager._window_stack[i].widget
    if widget ~= ui() then UIManager:close(widget) end
end
wait(0.3)
event("InkTermOpen")
wait(1.5)
local screen = assert(ui().inkterm:getScreen(), "the terminal did not open")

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
local function shown(r)
    return screen.vt:lineText(r, screen.view:line(r))
end

-- Hide the keyboard: the grid grows and the shell is told.
local rows_with_keyboard = screen.rows
tap(rowKey("keyboard"))
wait(0.5)
check("the keyboard is hidden", screen.keyboard_shown == false and not screen.keyboard:isVisible())
check("the grid grew (" .. rows_with_keyboard .. " -> " .. screen.rows .. " rows)", screen.rows > rows_with_keyboard)
check("the key row moved to the bottom", screen.keyrow_y + screen.keyrow_h == screen.height)

screen:addChars("seq 1 200\n")
wait(1.5)
check("the shell used the taller grid", shown(screen.rows - 1) == "200")
shot("inkterm-keyboard-hidden")

-- Swipe down (finger moves down): earlier output comes into view.
swipe("south", 0.5, 0.4)
wait(0.5)
local page = screen.rows - 1
check("one swipe scrolls one page back", screen.view.offset == page)
check("earlier lines are shown", shown(screen.rows - 1) == tostring(200 - page))
shot("inkterm-scrollback")
swipe("south", 0.5, 0.4)
check("a second swipe goes further", screen.view.offset == 2 * page)
swipe("north", 0.5, 0.4)
check("swiping up comes back", screen.view.offset == page)

-- Typing returns to the latest output.
screen:addChars("x")
wait(0.5)
check("typing jumps back to the prompt", screen.view.offset == 0)
screen:delChar()

-- A tap on the grid while looking at history returns to the latest output;
-- another tap brings the keyboard back.
swipe("south", 0.5, 0.4)
tap(0.5, 0.3)
check("a tap returns to the latest output", screen.view.offset == 0 and screen.keyboard_shown == false)
tap(0.5, 0.3)
wait(0.5)
check("a tap on the grid shows the keyboard", screen.keyboard_shown == true and screen.keyboard:isVisible())
check("the grid shrank again", screen.rows == rows_with_keyboard)
tap(rowKey("keyboard"))
wait(0.5)

-- Physical keyboard: letters arrive as text, Enter/arrows/Ctrl as key presses.
local Key = require("device/key")
local function press(name, mods)
    local held = { Ctrl = false, Alt = false, Shift = false }
    for k, v in pairs(mods or {}) do held[k] = v end
    UIManager:sendEvent(Event:new("KeyPress", Key:new(name, held)))
end
screen:addChars("clear\n")
wait(0.5)
press("E"); UIManager:sendEvent(Event:new("TextInput", "e"))
UIManager:sendEvent(Event:new("TextInput", "cho typed"))
press("Press")
wait(0.5)
check("physical keys type into the shell", shown(2) == "typed")
press("Up")
wait(0.3)
check("physical Up recalls the command", shown(3):find("echo typed$") ~= nil)
press("C", { Ctrl = true })
wait(0.3)
check("physical Ctrl+C reaches the shell", shown(3):find("%^C$") ~= nil)

-- A full-screen program: swipes become Page Up / Page Down.
screen:addChars("seq 1 500 | less\n")
wait(1)
check("less runs on the alternate screen", screen.vt.lines ~= screen.vt.main)
local first = shown(1)
swipe("north", 0.5, 0.4)
wait(0.5)
check("a swipe up pages forward in less (" .. first .. " -> " .. shown(1) .. ")",
    tonumber(shown(1)) and tonumber(shown(1)) > tonumber(first))
swipe("south", 0.5, 0.4)
wait(0.5)
check("a swipe down pages back", shown(1) == first)
screen:addChars("q")
wait(0.5)

-- The shell ends: one sentence, "Start again" or "Close".
screen:addChars("exit\n")
wait(1)
check("the terminal noticed the shell ended", screen.pty == nil and screen.shell_ended == true)
shot("inkterm-shell-ended")
local box = UIManager:getTopmostVisibleWidget()
check("a question is shown", box ~= screen and box.ok_callback ~= nil)
-- Find the "Start again" button inside the box and tap it.
local function findButton(widget, text, depth)
    if type(widget) ~= "table" or depth > 12 then return nil end
    if widget.text == text and widget.callback and widget.dimen then return widget end
    for _, child in ipairs(widget) do
        local found = findButton(child, text, depth + 1)
        if found then return found end
    end
end
local ok_button = assert(findButton(box, "Start again", 0), "no Start again button")
tap(ok_button.dimen.x + ok_button.dimen.w / 2, ok_button.dimen.y + ok_button.dimen.h / 2)
wait(1)
check("a new shell is running", screen.pty ~= nil and screen.pty:alive())
screen:addChars("echo back again\n")
wait(0.5)
check("the new shell answers", shown(2) == "back again")
shot("inkterm-restarted")
screen:close()
wait(0.3)
check("closed", ui().inkterm:getScreen() == nil)
