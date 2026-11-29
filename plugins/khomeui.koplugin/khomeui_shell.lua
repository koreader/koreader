--[[
The khome shell: the screen you are on whenever you are not inside a book.

    status bar   time, Wi-Fi, battery, light; tap it for Quick settings
    content      the active tab, or the page on top of the page stack
    bottom bar   Home · Library · Store · Apps · Settings

It is one full-screen window shown over KOReader's file browser (which stays
underneath, unseen). There is one shell for the whole session; main.lua shows and
hides it as the file browser comes and goes.

    local Shell = require("khomeui_shell")
    Shell:registerTab{
        id = "store", title = _("Store"), icon = "store", order = 30,
        build = function(shell, width, height) return widget end,
        on_show = function(shell) end,      -- optional: the tab came into view
        on_hide = function(shell) end,      -- optional: it went out of view
    }
    Shell:showTab("store")      -- switch tab (closes any open pages)
    Shell:updateTab("store")    -- build the tab again if it is the one on screen
    Shell:openBook(file)        -- into the reader; the shell comes back afterwards

Registering a tab with an id that exists replaces it. Tabs are ordered by `order`
(Home 10, Library 20, Store 30, Apps 40, Settings 50).

Pages (khomekit's Kit.Page) are pushed with Kit.push(page) and closed with Kit.pop():
the shell keeps the stack and shows the top page instead of the tab and bottom bar.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Event = require("ui/event")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local RectSpan = require("ui/widget/rectspan")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TopContainer = require("ui/widget/container/topcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local datetime = require("datetime")
local logger = require("logger")
local _ = require("gettext")
local Screen = Device.screen

local Kit = require("khomekit")
local Books = require("khomeui_books")
local Quick = require("khomeui_quick")

local floor, max = math.floor, math.max

local ShellWidget = InputContainer:extend{
    name = "khomeui_shell",
    covers_fullscreen = true,
}
for k, v in pairs(Kit.PageHost) do ShellWidget[k] = v end

function ShellWidget:init()
    self.tabs = {}        -- id -> tab
    self.tab_list = {}    -- tabs in bar order
    self.pages = {}
    self.current = "home"
    self.shown = false
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:hasKeys() then
        self.key_events.KhomeBack = { { Device.input.group.Back } }
        self.key_events.KhomeNextPage = { { Device.input.group.PgFwd } }
        self.key_events.KhomePrevPage = { { Device.input.group.PgBack } }
    end
    self.clock_task = function() self:onClockTick() end
end

-- ----------------------------------------------------------------------------
-- Tabs

--- Add a tab to the bottom bar, or replace the one with the same id.
function ShellWidget:registerTab(tab)
    assert(type(tab) == "table" and type(tab.id) == "string", "registerTab: a tab needs an id")
    assert(type(tab.build) == "function", "registerTab: a tab needs a build function")
    local old = self.tabs[tab.id]
    tab.order = tab.order or (old and old.order) or (#self.tab_list + 1) * 10
    tab.title = tab.title or tab.id
    self.tabs[tab.id] = tab
    local replaced = false
    for i, t in ipairs(self.tab_list) do
        if t.id == tab.id then
            self.tab_list[i] = tab
            replaced = true
        end
    end
    if not replaced then table.insert(self.tab_list, tab) end
    table.sort(self.tab_list, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.id < b.id
    end)
    if self.shown then self:rebuild("ui") end
    return tab
end

function ShellWidget:currentTab()
    return self.tabs[self.current] or self.tab_list[1]
end

--- Switch to a tab. Any open pages are closed: the tab itself is what shows.
function ShellWidget:showTab(id)
    local tab = self.tabs[id]
    if not tab then
        logger.warn("khomeui: no such tab:", id)
        return false
    end
    local previous = self:currentTab()
    local changed = previous ~= tab or #self.pages > 0
    self:clearPages()
    self.current = id
    if not self.shown then return true end
    if previous and previous ~= tab and previous.on_hide then previous.on_hide(self) end
    if changed or not self.body then
        self:rebuild("page")
    end
    if previous ~= tab and tab.on_show then tab.on_show(self) end
    return true
end

--- Build a tab again (its data changed), if it is the one on screen.
function ShellWidget:updateTab(id)
    if not self.shown or #self.pages > 0 then return end
    local tab = self:currentTab()
    if not tab or (id and tab.id ~= id) then return end
    self:rebuild("ui")
end

-- ----------------------------------------------------------------------------
-- Pages (the stack itself is Kit.PageHost)

function ShellWidget:pagesChanged()
    if self.shown then self:rebuild("page") end
end

--- The page on top builds again, or the tab if there is none.
function ShellWidget:updateTop()
    if not self.shown then return end
    self:rebuild("ui")
end

-- ----------------------------------------------------------------------------
-- Layout

function ShellWidget:statusParts()
    local parts = {}
    local powerd = Device:getPowerDevice()
    if Device:hasFrontlight() then
        local ok, level = pcall(function()
            if powerd:isFrontlightOn() then return powerd:frontlightIntensity() end
            return 0
        end)
        if ok then
            parts[#parts + 1] = "\u{263C} " .. (level and level > 0 and tostring(level) or _("Off"))
        end
    end
    if Device:hasWifiToggle() then
        local ok, on = pcall(function()
            return require("ui/network/manager"):isWifiOn()
        end)
        if ok then
            parts[#parts + 1] = on and ("\u{ECA8} " .. _("Wi-Fi")) or ("\u{ECA9} " .. _("Wi-Fi off"))
        end
    end
    if Device:hasBattery() then
        local ok, text = pcall(function()
            local capacity = powerd:getCapacity()
            local symbol = powerd:getBatterySymbol(powerd:isCharged(), powerd:isCharging(), capacity)
            return symbol .. " " .. capacity .. "%"
        end)
        if ok then parts[#parts + 1] = text end
    end
    return parts
end

function ShellWidget:timeText()
    return datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
end

function ShellWidget:buildStatusBar(width)
    local ts = Kit.touch_size()
    local pad = Kit.pad()
    local dimen = Geom:new{ w = width, h = ts }
    local clock = Kit.text(self:timeText(), "body", { bold = true })
    local right = Kit.text(table.concat(self:statusParts(), "    "), "small", {
        width = max(1, width - clock:getSize().w - 4 * pad),
    })
    local bar = OverlapGroup:new{
        dimen = dimen:copy(),
        allow_mirroring = false,
        LeftContainer:new{ dimen = dimen:copy(), HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, clock } },
        RightContainer:new{ dimen = dimen:copy(), HorizontalGroup:new{ right, HorizontalSpan:new{ width = pad } } },
    }
    -- A word in the middle says what a tap does, when there is room for it.
    local hint = Kit.text(_("Quick settings") .. " \u{25BE}", "small")
    local free = width - 2 * max(clock:getSize().w, right:getSize().w) - 6 * pad
    if hint:getSize().w <= free then
        table.insert(bar, CenterContainer:new{ dimen = dimen:copy(), hint })
    else
        hint:free()
    end
    return Kit.tappable{
        VerticalGroup:new{ align = "left", bar, Kit.line(width, Size.line.medium) },
        on_tap = function() self:showQuickSettings() end,
    }
end

function ShellWidget:buildBottomBar(width)
    local ts = Kit.touch_size()
    local pad = Kit.pad()
    local n = max(1, #self.tab_list)
    local tab_w = floor(width / n)
    local icon_size = floor(ts * 0.42)
    local current = self:currentTab()
    local cells = {}
    local height = ts
    for i, tab in ipairs(self.tab_list) do
        local active = tab == current
        local label = Kit.text(tab.title, "small", { bold = active, width = tab_w - pad })
        local content = VerticalGroup:new{
            align = "center",
            Kit.icon(tab.icon or tab.id, icon_size),
            VerticalSpan:new{ width = floor(pad / 4) },
            label,
        }
        cells[i] = { tab = tab, active = active, content = content }
        height = max(height, content:getSize().h + pad)
    end
    local row = HorizontalGroup:new{ align = "center" }
    for i, cell in ipairs(cells) do
        local w = i == n and (width - tab_w * (n - 1)) or tab_w
        table.insert(row, Kit.tappable{
            FrameContainer:new{
                width = w, height = height, padding = 0, margin = 0, bordersize = 0,
                background = Blitbuffer.COLOR_WHITE,
                invert = cell.active, -- the active tab is white on black
                CenterContainer:new{ dimen = Geom:new{ w = w, h = height }, cell.content },
            },
            on_tap = function() self:showTab(cell.tab.id) end,
        })
    end
    return VerticalGroup:new{ align = "left", Kit.line(width, Size.line.thick), row }
end

function ShellWidget:buildBody(width, height)
    local page = self:topPage()
    if page then
        page:layout(width, height)
        return page
    end
    local tab = self:currentTab()
    if not tab then return RectSpan:new{ width = width, height = height } end
    local bar = self:buildBottomBar(width)
    local content_h = height - bar:getSize().h
    local ok, content = pcall(tab.build, self, width, content_h)
    if not ok then
        logger.err("khomeui: building tab", tab.id, "failed:", content)
        content = CenterContainer:new{
            dimen = Geom:new{ w = width, h = content_h },
            Kit.text(_("This screen couldn't be shown. Restart khome and try again."), "body",
                { wrap = true, align = "center", width = width - 4 * Kit.pad() }),
        }
    end
    return VerticalGroup:new{
        align = "left",
        TopContainer:new{ dimen = Geom:new{ w = width, h = content_h }, content },
        bar,
    }
end

--- Build everything again and repaint. kind: a Kit.refresh kind, or nil for no refresh.
function ShellWidget:rebuild(kind)
    local width, height = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = width, h = height }
    -- Everything that was on screen is let go (a page that is still on the stack is
    -- laid out again when it comes back to the top).
    if self[1] then self[1]:free() end
    self.status_bar = self:buildStatusBar(width)
    local body_h = height - self.status_bar:getSize().h
    self.body = self:buildBody(width, body_h)
    self.body_box = TopContainer:new{ dimen = Geom:new{ w = width, h = body_h }, self.body }
    self.status_box = FrameContainer:new{
        padding = 0, margin = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        self.status_bar,
    }
    self[1] = FrameContainer:new{
        width = width, height = height, padding = 0, margin = 0, bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{ align = "left", self.status_box, self.body_box },
    }
    if kind and self.shown then Kit.refresh(kind) end
end

-- Only the status bar changed.
function ShellWidget:updateStatus()
    if not self.shown or not self.status_box then return end
    self.status_bar:free()
    self.status_bar = self:buildStatusBar(self.dimen.w)
    self.status_box[1] = self.status_bar
    Kit.refresh("ui", Geom:new{ x = 0, y = 0, w = self.dimen.w, h = self.status_bar:getSize().h })
end

-- ----------------------------------------------------------------------------
-- Showing and hiding

--- Put the shell on screen, over `ui` (the file browser).
function ShellWidget:show(ui)
    self.ui = ui or self.ui
    if self.shown then return end
    self.shown = true
    self.stock_mode = false
    Kit.setHost(self)
    Kit.Covers.pause(false)
    if not self.tabs[self.current] then self.current = self.tab_list[1] and self.tab_list[1].id end
    Books.Library:refreshStates()
    self:rebuild(nil)
    UIManager:show(self, "full")
    self:scheduleClock()
    local tab = self:currentTab()
    if tab and tab.on_show and #self.pages == 0 then tab.on_show(self) end
end

--- Take the shell off screen (a book is opening, or KOReader is closing).
function ShellWidget:hide(refresh)
    if not self.shown then return end
    self.shown = false
    UIManager:unschedule(self.clock_task)
    Kit.closePanels()
    Kit.Covers.pause(true)
    local tab = self:currentTab()
    if tab and tab.on_hide then tab.on_hide(self) end
    UIManager:close(self, refresh)
end

function ShellWidget:onCloseWidget()
    -- Closed from outside (UIManager:close): keep our own record straight.
    if self.shown then
        self.shown = false
        UIManager:unschedule(self.clock_task)
        Kit.Covers.pause(true)
    end
end

--- Leave khome's screens for KOReader's own file browser, until the next "Home".
function ShellWidget:showStockFileBrowser()
    self.stock_mode = true
    self:hide("full")
end

--- Open a book. The shell goes away with the file browser and returns when the book is closed.
function ShellWidget:openBook(file)
    local ReaderUI = require("apps/reader/readerui")
    ReaderUI:showReader(file)
end

function ShellWidget:showQuickSettings()
    Quick.show(self)
end

-- ----------------------------------------------------------------------------
-- Clock and events

function ShellWidget:scheduleClock()
    UIManager:unschedule(self.clock_task)
    if not self.shown then return end
    UIManager:scheduleIn(61 - tonumber(os.date("%S")), self.clock_task)
end

function ShellWidget:onClockTick()
    if not self.shown then return end
    self:updateStatus()
    self:scheduleClock()
end

local function statusEvent(self)
    self:updateStatus()
end
ShellWidget.onCharging = statusEvent
ShellWidget.onNotCharging = statusEvent
ShellWidget.onNetworkConnected = statusEvent
ShellWidget.onNetworkDisconnected = statusEvent
ShellWidget.onFrontlightStateChanged = statusEvent
ShellWidget.onTimeFormatChanged = statusEvent

function ShellWidget:onResume()
    if not self.shown then return end
    self:updateStatus()
    self:scheduleClock()
end

function ShellWidget:onSuspend()
    UIManager:unschedule(self.clock_task)
end

function ShellWidget:onScreenResize()
    if self.shown then self:rebuild("full") end
end
ShellWidget.onSetRotationMode = ShellWidget.onScreenResize

function ShellWidget:onKhomeUIScaleChanged()
    if self.shown then self:rebuild("full") end
end

function ShellWidget:handleEvent(event)
    if event.handler == "onGesture" and #self.pages > 0 and Kit.isBackSwipe(event.args[1]) then
        self:popPage()
        return true
    end
    return InputContainer.handleEvent(self, event)
end

function ShellWidget:onKhomeBack()
    if #self.pages > 0 then
        self:popPage()
    elseif self.current ~= "home" and self.tabs.home then
        self:showTab("home")
    end
    return true
end

function ShellWidget:onHome()
    if self.tabs.home then self:showTab("home") end
    return true
end

function ShellWidget:onKhomeNextPage()
    self:propagateEvent(Event:new("KitPageTurn", 1))
    return true
end

function ShellWidget:onKhomePrevPage()
    self:propagateEvent(Event:new("KitPageTurn", -1))
    return true
end

-- One shell for the session.
local Shell = ShellWidget:new{}

return Shell
