-- InkTerm: a shell session with the on-screen keyboard and the key row.
--   tools/khome-tests/emu.sh -o /tmp/inkterm-shots -e KHOME_INKTERM_HOME=/tmp/inkterm-home \
--       tools/khome-tests/emu/inkterm_open.lua
-- (an empty KHOME_INKTERM_HOME keeps the prompt free of the developer's own shell setup)
-- A fresh emulator profile greets with a few notices; clear them first.
local UIManager = require("ui/uimanager")
for i = #UIManager._window_stack, 1, -1 do
    local widget = UIManager._window_stack[i].widget
    if widget ~= ui() then UIManager:close(widget) end
end
wait(0.3)
event("InkTermOpen")
wait(1.5)
local screen = assert(ui().inkterm:getScreen(), "the terminal did not open")
screen:addChars("ls -la /\n")
wait(1.5)
screen:addChars("echo hello from InkTerm")
wait(1)
shot("inkterm-open")
print(("khome-emu: grid %dx%d, cell %dx%d px, font size %d"):format(
    screen.cols, screen.rows, screen.cell_w, screen.cell_h, screen.font_size))
print(screen.vt:screenText())
