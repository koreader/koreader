--[[
khome emulator driver (test tool, never shipped: tools/ is excluded from releases).

Installed as a user patch into a throwaway KO_HOME by tools/khome-tests/emu.sh.
Runs the Lua file named by KHOME_EMU_SCRIPT as a coroutine once the UI is up, with
a few helpers so a script reads like a list of steps:

    wait(1)                 -- seconds
    shot("home")            -- writes $KHOME_EMU_OUT/home.png
    tap(x, y)               -- pixels; values in 0..1 are fractions of the screen
    swipe("west")           -- or north/south/east, across the middle of the screen
    hold(x, y)
    key("Back")
    event("ShowKhomeHome")  -- broadcast a KOReader event (extra args allowed)
    ui()                    -- the running FileManager or ReaderUI
    quit()

The script ends the emulator when it returns (or errors: the error is printed and the
exit code is 1).
--]]

local script_path = os.getenv("KHOME_EMU_SCRIPT")
if not script_path then return end

local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local Screen = Device.screen
local out_dir = os.getenv("KHOME_EMU_OUT") or "."

-- The emulator's screen is colour, which makes KOReader show a one-time notice over
-- the first screen. It never appears in a khome session; keep it out of screenshots.
if G_reader_settings and not G_reader_settings:has("color_rendering") then
    G_reader_settings:makeTrue("color_rendering")
end

local co
local failed = false

local function resume(...)
    local ok, err = coroutine.resume(co, ...)
    if not ok then
        io.stderr:write("khome-emu: script error: ", tostring(err), "\n", debug.traceback(co), "\n")
        failed = true
    end
    if not ok or coroutine.status(co) == "dead" then
        UIManager:nextTick(function()
            if failed then os.exit(1) end
            UIManager:quit(0)
        end)
    end
end

local function px(v, total)
    if v >= 0 and v <= 1 then return math.floor(v * total) end
    return v
end

local function gesture(ges)
    ges.time = time.now()
    UIManager:sendEvent(Event:new("Gesture", ges))
end

local env = setmetatable({}, { __index = _G })

function env.wait(seconds)
    UIManager:scheduleIn(seconds or 0.5, resume)
    coroutine.yield()
end

function env.shot(name)
    -- Let pending repaints land first.
    UIManager:forceRePaint()
    env.wait(0.3)
    UIManager:forceRePaint()
    local path = string.format("%s/%s.png", out_dir, name)
    Screen:shot(path)
    io.stdout:write("khome-emu: wrote ", path, "\n")
end

function env.tap(x, y)
    local w, h = Screen:getWidth(), Screen:getHeight()
    gesture{ ges = "tap", pos = Geom:new{ x = px(x, w), y = px(y, h), w = 0, h = 0 } }
    env.wait(0.5)
end

function env.hold(x, y)
    local w, h = Screen:getWidth(), Screen:getHeight()
    gesture{ ges = "hold", pos = Geom:new{ x = px(x, w), y = px(y, h), w = 0, h = 0 } }
    env.wait(0.5)
end

function env.swipe(direction, x, y)
    local w, h = Screen:getWidth(), Screen:getHeight()
    gesture{
        ges = "swipe", direction = direction, distance = math.floor(math.min(w, h) / 2),
        pos = Geom:new{ x = px(x or 0.5, w), y = px(y or 0.5, h), w = 0, h = 0 },
    }
    env.wait(0.5)
end

function env.key(name)
    UIManager:sendEvent(Event:new("KeyPress", require("device/key"):new(name, Device.input.modifiers)))
    env.wait(0.3)
end

function env.event(name, ...)
    UIManager:broadcastEvent(Event:new(name, ...))
    env.wait(0.5)
end

function env.ui()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return (ReaderUI and ReaderUI.instance) or (FileManager and FileManager.instance)
end

function env.quit()
    UIManager:quit(0)
    coroutine.yield()
end

local chunk, err = loadfile(script_path)
if not chunk then
    io.stderr:write("khome-emu: ", tostring(err), "\n")
    os.exit(1)
end
setfenv(chunk, env)
co = coroutine.create(chunk)

-- Start once the first screen has had time to come up.
UIManager:scheduleIn(tonumber(os.getenv("KHOME_EMU_DELAY")) or 2, resume)
