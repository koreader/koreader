-- InkTerm: how colours (as greys), bold, underline, inverse and line drawing look,
-- and a full-screen editor.
--   tools/khome-tests/emu.sh -o /tmp/inkterm-shots -e KHOME_INKTERM_HOME=/tmp/inkterm-home \
--       tools/khome-tests/emu/inkterm_colours.lua
local UIManager = require("ui/uimanager")
for i = #UIManager._window_stack, 1, -1 do
    local widget = UIManager._window_stack[i].widget
    if widget ~= ui() then UIManager:close(widget) end
end
wait(0.3)
event("InkTermOpen")
wait(1.5)
local screen = assert(ui().inkterm:getScreen(), "the terminal did not open")
local e = "\\033"
local lines = {
    ("printf 'plain  %s[1mbold%s[0m  %s[4munderline%s[0m  %s[7minverse%s[0m  %s[2mdim%s[0m  %s[1;4;7mall three%s[0m\\n'")
        :gsub("%%s", e),
    "printf 'text colours:   '; for c in 30 31 32 33 34 35 36 37; do printf '" .. e .. "[%sm c%s " .. e .. "[0m' $c $c; done; echo",
    "printf 'bright colours: '; for c in 90 91 92 93 94 95 96 97; do printf '" .. e .. "[%sm c%s " .. e .. "[0m' $c $c; done; echo",
    "printf 'backgrounds:    '; for c in 40 41 42 43 44 45 46 47; do printf '" .. e .. "[%sm b%s " .. e .. "[0m' $c $c; done; echo",
    "printf 'bright backgr.: '; for c in 100 101 102 103 104 105 106 107; do printf '" .. e .. "[%sm b%s" .. e .. "[0m' $c $c; done; echo",
    "printf 'grey ramp:      '; for c in $(seq 232 255); do printf '" .. e .. "[48;5;%sm  " .. e .. "[0m' $c; done; echo",
    "printf '" .. e .. "[37;44m white on blue " .. e .. "[0m " .. e .. "[30;43m black on yellow " .. e .. "[0m " .. e .. "[1;31m bold red " .. e .. "[0m " .. e .. "[97m bright white " .. e .. "[0m\\n'",
    "printf '" .. e .. "(0lqqqqqqqqwqqqqqqqqk\\nx" .. e .. "(B name   " .. e .. "(0x" .. e .. "(B size   " .. e .. "(0x\\ntqqqqqqqqnqqqqqqqqu\\nx" .. e .. "(B books  " .. e .. "(0x" .. e .. "(B 1.2 GB " .. e .. "(0x\\nmqqqqqqqqvqqqqqqqqj" .. e .. "(B\\n'",
    "echo 'other letters: café naïve € → ✓ αβγ Ж 日本'",
    "clear",
}
-- Run them from a file so the commands themselves don't fill the screen.
local path = os.getenv("KHOME_EMU_OUT") .. "/inkterm-demo.sh"
local f = assert(io.open(path, "w"))
f:write(table.concat(lines, "\n", 1, #lines - 1), "\n")
f:close()
screen:addChars("clear; sh " .. path .. "\n")
wait(1.5)
shot("inkterm-colours")

-- A full-screen program: vi on the alternate screen, with the cursor in the text.
screen:addChars("clear; vi " .. path .. "\n")
wait(1.5)
screen:addChars("3G")
wait(0.5)
shot("inkterm-vi")
screen:sendKey("esc")
screen:addChars(":q!\n")
wait(0.5)
os.remove(path)
