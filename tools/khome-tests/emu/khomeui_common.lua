--[[
Shared steps for the khomeui emulator scripts (loaded by them, not run on its own).

    local H = load_helpers()     -- see the top of khomeui_tour.lua

Gives H.shell (the khome shell), H.Kit, and a few helpers that find places on the
screen from the kit's own sizes, so the same script works at any resolution.
--]]
local UIManager = require("ui/uimanager")
local Device = require("device")
local Screen = Device.screen

local H = {}

-- A fresh emulator profile greets with a few notices; clear them.
function H.clearNotices()
    wait(1)
    for i = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[i].widget
        if widget ~= ui() and widget.name ~= "khomeui_shell" then UIManager:close(widget) end
    end
    wait(0.3)
end

function H.start()
    H.clearNotices()
    H.Kit = require("khomekit")
    H.Books = require("khomeui_books")
    H.shell = assert(ui().khomeui and ui().khomeui.shell, "the khome shell is not there")
    assert(H.shell.shown, "the khome shell is not on screen")
    H.w, H.h = Screen:getWidth(), Screen:getHeight()
    H.ts = H.Kit.touch_size()
    return H
end

-- Wait until the library has been looked through.
function H.waitForLibrary(seconds)
    local waited = 0
    while H.Books.Library.state ~= "ready" and waited < (seconds or 20) do
        wait(0.5)
        waited = waited + 0.5
    end
    assert(H.Books.Library.state == "ready", "the library was not ready in time")
    wait(0.5)
end

-- Tap the n-th tab of the bottom bar (1 = Home).
function H.tapTab(n)
    local count = #H.shell.tab_list
    tap(math.floor(H.w * (n - 0.5) / count), H.h - math.floor(H.ts / 2))
end

-- Tap the status bar (opens Quick settings).
function H.tapStatus()
    tap(math.floor(H.w / 2), math.floor(H.ts / 2))
end

-- Tap the Back button of a page.
function H.tapBack()
    tap(math.floor(H.ts * 0.8), math.floor(H.ts * 1.5))
end

-- Tap the n-th of the Library's three toolbar buttons.
function H.tapToolbar(n)
    tap(math.floor(H.w * (n - 0.5) / 3), math.floor(H.ts * 1.6))
end

-- The middle of a widget that has been painted.
function H.centre(widget)
    local d = assert(widget.dimen, "the widget has not been painted")
    return d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2)
end

-- Find painted widgets in a tree for which test(widget) is true, in paint order.
function H.find(root, test, found)
    found = found or {}
    if type(root) ~= "table" then return found end
    if test(root) then found[#found + 1] = root end
    for _, child in ipairs(root) do H.find(child, test, found) end
    return found
end

-- The tappable book tiles/rows on screen (they have both a tap and a hold action).
function H.bookWidgets()
    return H.find(H.shell[1], function(w)
        return rawget(w, "on_hold") ~= nil and rawget(w, "on_tap") ~= nil
    end)
end

function H.closePanels()
    H.Kit.closePanels()
    wait(0.3)
end

return H
