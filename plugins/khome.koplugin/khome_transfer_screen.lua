--[[
The on-device screen for "Send books over Wi-Fi".

    local TransferScreen = require("khome_transfer_screen")
    UIManager:show(TransferScreen:new{})

The server (khome_transfer.lua) runs exactly as long as this screen is open:
it starts in init() and stops in onCloseWidget().

What is shown is described by a plain "view" table and drawn by one function,
TransferScreen:buildLayout(view), so a shared UI kit can restyle it later without
touching the logic.

Options (all optional; for tests and the emulator):
  dir       folder to save books to (default: the library folder)
  ip, port  address and first port to use
  net       replacement for Transfer.net ({ isOnline, turnOn, localIP })
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local QRWidget = require("ui/widget/qrwidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local time = require("ui/time")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext
local Screen = Device.screen

local Transfer = require("khome_transfer")

local TransferScreen = InputContainer:extend{
    name = "khome_transfer_screen",
    covers_fullscreen = true,
    dir = nil,
    ip = nil,
    port = nil,
    net = nil,
    -- Seconds between repaints while a book is arriving (e-ink: don't flicker).
    progress_interval_s = 3,
    -- Seconds to wait before repainting after a book starts, arrives or fails.
    refresh_delay_s = 0.3,
}

-- 9 mm, the smallest comfortable touch target on e-ink.
local function touchSize()
    return math.ceil(9 * Screen:getDPI() / 25.4)
end

function TransferScreen:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.net = self.net or Transfer.net
    self.entries = {}     -- finished books, oldest first: { text = "Received: …" }
    self.receiving = {}   -- name -> percent, books arriving right now
    self.received_count = 0
    self.refresh_task = function()
        self.refresh_pending = false
        if not self.closed then self:refresh() end
    end
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    self:startService()
    self:refresh(true)
end

-- --------------------------------------------------------------------------
-- Server lifetime

function TransferScreen:startService()
    self:stopService()
    self.problem = nil
    if not self.net.isOnline() then
        self.problem = "offline"
        return
    end
    local service = Transfer.Service:new{
        dir = self.dir,
        ip = self.ip or self.net.localIP(),
        port = self.port,
        on_event = function(kind, info) self:onTransferEvent(kind, info) end,
    }
    local ok, err = service:start()
    if ok then
        self.service = service
    else
        self.problem = err == "network" and "offline" or "failed"
    end
end

function TransferScreen:stopService()
    if self.service then
        self.service:stop()
        self.service = nil
    end
end

-- Repaint soon. Many events in a row (a batch of small books) become one repaint.
function TransferScreen:requestRefresh()
    if self.refresh_pending or self.closed then return end
    self.refresh_pending = true
    UIManager:scheduleIn(self.refresh_delay_s, self.refresh_task)
end

function TransferScreen:onTransferEvent(kind, info)
    if self.closed then return end
    if kind == "start" then
        self.receiving[info.name] = 0
        self:requestRefresh()
    elseif kind == "progress" then
        self.receiving[info.name] = math.floor(info.received * 100 / info.size)
        if time.to_s(time.now() - self.last_paint) >= self.progress_interval_s then
            self:requestRefresh()
        end
    elseif kind == "done" then
        self.receiving[info.name] = nil
        self.received_count = self.received_count + 1
        table.insert(self.entries, { text = T(_("Received: %1"), info.name) })
        self:requestRefresh()
    elseif kind == "failed" then
        self.receiving[info.name] = nil
        table.insert(self.entries, { text = T(_("Not received: %1"), info.name) })
        self:requestRefresh()
    elseif kind == "idle" then
        self:onClose()
        UIManager:show(InfoMessage:new{
            text = _("Wi-Fi transfer was closed because no books were sent for a while."),
        })
    end
end

-- --------------------------------------------------------------------------
-- What to show

function TransferScreen:currentView()
    if self.problem == "offline" then
        return {
            mode = "message",
            text = _("Wi-Fi is off. Turn it on to send books to this Kindle."),
            button_text = _("Turn on Wi-Fi"),
            button_callback = function() self:turnOnWifi() end,
        }
    elseif self.problem or not self.service then
        return {
            mode = "message",
            text = _("Wi-Fi transfer couldn't start. Close this screen and try again."),
        }
    end
    local lines = {}
    for _i, entry in ipairs(self.entries) do lines[#lines + 1] = entry.text end
    local names = {}
    for name in pairs(self.receiving) do names[#names + 1] = name end
    table.sort(names)
    for _i, name in ipairs(names) do
        lines[#lines + 1] = T(_("Receiving: %1 (%2%)"), name, self.receiving[name])
    end
    local summary
    if self.received_count == 0 then
        summary = _("Books you send will be listed here.")
    else
        summary = T(N_("1 book received", "%1 books received", self.received_count), self.received_count)
    end
    return {
        mode = "ready",
        instruction = _("Scan this code with your phone, or type the address into a web browser on a computer. Both must be on the same Wi-Fi as this Kindle."),
        url = self.service.url,
        address = self.service.address,
        code_text = T(_("Code: %1"), self.service.code),
        summary = summary,
        lines = lines,
    }
end

-- --------------------------------------------------------------------------
-- Layout: the only place that builds widgets

-- A single line of text in the largest of `sizes` that fits `max_width`.
local function fittedText(text, face_name, sizes, max_width, bold)
    local widget
    for _i, size in ipairs(sizes) do
        if widget then widget:free() end
        widget = TextWidget:new{ text = text, face = Font:getFace(face_name, size), bold = bold, max_width = max_width }
        if not widget:isTruncated() then break end
    end
    return widget
end

function TransferScreen:buildLayout(view)
    local width, height = self.dimen.w, self.dimen.h
    local margin = Screen:scaleBySize(24)
    local gap = Screen:scaleBySize(14)
    local inner_width = width - 2 * margin
    local button_height = math.max(touchSize(), Screen:scaleBySize(56))
    local text_face = Font:getFace("cfont", 22)
    local small_face = Font:getFace("cfont", 20)

    local title_bar = TitleBar:new{
        width = width,
        fullscreen = true,
        with_bottom_line = true,
        title = _("Send books over Wi-Fi"),
        close_callback = function() self:onClose() end,
        show_parent = self,
    }
    local close_button = Button:new{
        text = _("Done"),
        width = inner_width,
        height = button_height,
        text_font_size = 24,
        radius = Size.radius.button,
        callback = function() self:onClose() end,
        show_parent = self,
    }

    local content = VerticalGroup:new{ align = "center" }
    local function add(widget, space_after)
        table.insert(content, widget)
        table.insert(content, VerticalSpan:new{ width = space_after or gap })
    end
    local function used()
        content:resetLayout() -- the group caches its size; it is still growing
        return content:getSize().h
    end
    -- The room between the title bar and the Done button (which keeps a margin below it).
    local content_height = height - title_bar:getHeight() - gap - button_height - margin
    self.list_frame = nil

    table.insert(content, VerticalSpan:new{ width = margin })
    if view.mode == "message" then
        add(TextBoxWidget:new{
            text = view.text, face = Font:getFace("cfont", 24), width = inner_width, alignment = "center",
        }, margin)
        if view.button_text then
            add(Button:new{
                text = view.button_text,
                width = inner_width,
                height = button_height,
                text_font_size = 24,
                radius = Size.radius.button,
                callback = view.button_callback,
                show_parent = self,
            })
        end
    else
        add(TextBoxWidget:new{ text = view.instruction, face = text_face, width = inner_width, alignment = "center" })

        -- The code is drawn in whole pixels per square (never scaled), with the
        -- white margin scanners need around it.
        local quiet = Screen:scaleBySize(8)
        local qr_max = math.floor(math.min(inner_width * 0.42, height * 0.26))
        local qr = QRWidget:new{ text = view.url, width = qr_max, height = qr_max, scale_factor = 1 }
        if qr.image then
            qr.width, qr.height = qr.image:getWidth(), qr.image:getHeight()
            add(FrameContainer:new{
                padding = quiet, margin = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
                qr,
            }, 0)
        end

        add(fittedText(view.address, "cfont", { 30, 28, 26, 24, 22, 20, 18 }, inner_width, true), Screen:scaleBySize(4))
        add(fittedText(view.code_text, "infont", { 24, 22, 20, 18, 16 }, inner_width, false))
        add(LineWidget:new{ dimen = Geom:new{ w = inner_width, h = Size.line.medium }, background = Blitbuffer.COLOR_DARK_GRAY })

        -- The list of books takes whatever room is left.
        local list = VerticalGroup:new{ align = "left" }
        local summary = TextWidget:new{ text = view.summary, face = text_face, bold = true, max_width = inner_width }
        table.insert(list, summary)
        local list_height = math.max(summary:getSize().h, content_height - used())
        local room = list_height - summary:getSize().h
        local line_height = TextWidget:new{ text = "Ag", face = small_face }:getSize().h + Screen:scaleBySize(6)
        local max_lines = math.max(0, math.floor(room / line_height))
        local first = math.max(1, #view.lines - max_lines + 1)
        for i = first, #view.lines do
            table.insert(list, VerticalSpan:new{ width = Screen:scaleBySize(6) })
            table.insert(list, TextWidget:new{ text = view.lines[i], face = small_face, max_width = inner_width })
        end
        self.list_frame = FrameContainer:new{
            padding = 0, margin = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
            OverlapGroup:new{
                dimen = Geom:new{ w = inner_width, h = list_height },
                allow_mirroring = false,
                list,
            },
        }
        table.insert(content, self.list_frame)
    end

    local filler = gap + math.max(0, content_height - used())
    return FrameContainer:new{
        width = width, height = height,
        padding = 0, margin = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "center",
            title_bar,
            CenterContainer:new{ dimen = Geom:new{ w = width, h = used() }, content },
            VerticalSpan:new{ width = filler },
            close_button,
            VerticalSpan:new{ width = margin },
        },
    }
end

-- Rebuild and repaint. Small changes (the list) use a gentle refresh of that area only.
function TransferScreen:refresh(first_time)
    local list_only = not first_time and self.list_frame ~= nil
    if self[1] then self[1]:free() end
    self[1] = self:buildLayout(self:currentView())
    self.last_paint = time.now()
    if first_time then return end
    list_only = list_only and self.list_frame ~= nil
    UIManager:setDirty(self, function()
        local frame = list_only and self.list_frame
        return "ui", (frame and frame.dimen) or self.dimen
    end)
end

-- --------------------------------------------------------------------------
-- Actions and events

function TransferScreen:turnOnWifi()
    self.net.turnOn(function()
        -- Runs once Wi-Fi is connected (the screen may have been closed meanwhile).
        if self.closed then return end
        if not self.service then
            self:startService()
            self:refresh()
        end
    end)
end

function TransferScreen:onNetworkConnected()
    if not self.closed and not self.service then
        self:startService()
        self:refresh()
    end
end

function TransferScreen:onNetworkDisconnected()
    if self.closed then return end
    self:stopService()
    self.problem = "offline"
    self:refresh()
end

function TransferScreen:onShow()
    UIManager:setDirty(self, function() return "full", self.dimen end)
    return true
end

function TransferScreen:onScreenResize(dimen)
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self:refresh()
end

-- Going to sleep turns Wi-Fi off: stop serving rather than pretend.
function TransferScreen:onSuspend()
    self:onClose()
end

-- KOReader is going away without closing its windows one by one: stop serving now,
-- so the firewall and the sleep setting are put back. (The event carries on.)
function TransferScreen:onExit()
    self:stopService()
end
TransferScreen.onRestart = TransferScreen.onExit
TransferScreen.onReboot = TransferScreen.onExit
TransferScreen.onPowerOff = TransferScreen.onExit

function TransferScreen:onClose()
    if self.closed then return true end
    UIManager:close(self)
    return true
end

function TransferScreen:onCloseWidget()
    self.closed = true
    UIManager:unschedule(self.refresh_task)
    self:stopService()
    UIManager:setDirty(nil, function() return "ui", self.dimen end)
end

return TransferScreen
