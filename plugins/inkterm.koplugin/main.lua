--[[
InkTerm: a terminal for khome.

  vt.lua               VT100/xterm engine (plain Lua)
  pty.lua              the shell on a pseudo-terminal (LuaJIT FFI)
  inkterm_session.lua  which shell, which environment
  inkterm_keys.lua     keys -> bytes
  inkterm_view.lua     grid size, greys, dirty rows, history, refresh pacing
  inkterm_screen.lua   the full-screen widget

Open it with the "Terminal" entry in the main menu, the Dispatcher action
"Terminal" (gestures, profiles), or the event InkTermOpen.
--]]

local Device = require("device")
local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

-- A plugin's folder is only on package.path while it loads: require our own
-- modules here, not later.
local InkTermScreen = require("inkterm_screen")

local InkTerm = WidgetContainer:extend{
    name = "inkterm",
    is_doc_only = false,
}

-- One terminal at a time, shared by the file manager's and the reader's
-- instance of this plugin.
local open_screen = nil

function InkTerm:init()
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function InkTerm:onDispatcherRegisterActions()
    Dispatcher:registerAction("inkterm_open", {
        category = "none", event = "InkTermOpen", title = _("Terminal"), device = true,
    })
end

function InkTerm:addToMainMenu(menu_items)
    menu_items.inkterm = {
        text = _("Terminal"),
        sorting_hint = "more_tools",
        callback = function()
            self:open()
        end,
    }
end

-- The open terminal screen, if any (used by tests and other plugins).
function InkTerm:getScreen()
    return open_screen
end

function InkTerm:open()
    if open_screen then return open_screen end
    local screen
    screen = InkTermScreen:new{
        session_opts = { is_kindle = Device:isKindle() },
        on_close = function()
            if open_screen == screen then open_screen = nil end
        end,
    }
    open_screen = screen
    UIManager:show(screen)
    return screen
end

function InkTerm:onInkTermOpen()
    self:open()
    return true
end

-- KOReader's own terminal plugin answers this event when it is enabled; when it
-- isn't, shortcuts made for it open this terminal instead.
function InkTerm:onTerminalStart()
    if self.ui and self.ui.terminal ~= nil then return end
    self:open()
    return true
end

return InkTerm
