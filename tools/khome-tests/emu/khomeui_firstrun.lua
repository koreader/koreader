--[[
Walks through the first-start welcome, one screenshot per step.

    tools/khome-tests/emu.sh -e KHOME_FIRST_RUN=1 -o /tmp/khomeui-shots tools/khome-tests/emu/khomeui_firstrun.lua <library folder>
--]]
wait(2)
local FirstRun = require("khomeui_firstrun")
local wizard = assert(FirstRun.active, "the welcome should start by itself the first time")
assert(not G_reader_settings:isTrue("khome_first_run_done"))
shot("welcome_1_" .. FirstRun.STEPS[1])
for index = 2, #FirstRun.STEPS do
    wizard:show(index)
    wait(0.5)
    shot("welcome_" .. index .. "_" .. FirstRun.STEPS[index])
end
-- The time zone step changes the clock.
assert(FirstRun.setZone(330) == "<+0530>-5:30")
local utc = os.date("!*t")
local here = os.date("*t")
local diff = ((here.hour * 60 + here.min) - (utc.hour * 60 + utc.min)) % 1440
assert(diff == 330, "clock should be 5:30 ahead of UTC, is " .. diff .. " minutes")
FirstRun.setZone(0)
wizard:finish()
wait(0.5)
assert(G_reader_settings:isTrue("khome_first_run_done"))
assert(FirstRun.active == nil)
assert(not FirstRun.maybeStart(require("khomeui_shell")), "it must not start a second time")
shot("welcome_done_home")
io.stdout:write("khome-emu: first run ok\n")
