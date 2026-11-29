--[[
khomekit: the small set of building blocks every khome screen is made of.

    local Kit = require("khomekit")   -- from another plugin: require it inside a function

Everything here follows khome's e-ink rules: touch targets are at least 9 mm, text is
black on white, nothing animates, lists turn pages instead of scrolling, and every
size follows one setting, `khome_ui_scale` (0.85 to 1.5).

SIZES AND TEXT
    Kit.touch_size()            pixels of a comfortable touch target (never under 9 mm)
    Kit.pad()                   the standard gap between things
    Kit.mm(n)                   n millimetres in pixels
    Kit.face(role)              font for "title", "heading", "body" or "small"
    Kit.scale() / Kit.setScale(n)   read / change the size of the whole interface
    Kit.text(text, role, { width=, wrap=true, max_lines=, align="center", bold= })
    Kit.icon(name, size)        an icon from resources/khome/icons or KOReader's own
    Kit.logo(size)              the khome logo; Kit.logoRow{ text = } puts it in a list, centred

PAGES (a full screen with a big Back button; the shell keeps them on a stack)
    local page = Kit.Page:new{
        title = _("Display"),
        rows = function(page) return { ...rows... } end,   -- a paged list, or instead:
        -- build = function(page, width, height) return widget end,
        right = { text = _("Search"), on_tap = function(page) end },   -- optional
        footer = function(page, width) return Kit.buttonRow{ width = width, ... } end, -- optional
        on_close = function(page) end,                                 -- optional
    }
    Kit.push(page)      -- show it
    page:update()       -- build it again after something changed (keeps the list page)
    Kit.pop()           -- go back (so do the Back button, the Back key and a swipe from the left edge)

LISTS (pages of rows; swipe or the Previous/Next buttons turn the page)
    Kit.List:new{ width =, height =, rows = { ... }, page = 1, on_page_change = function(n) end }
    Kit.Grid:new{ width =, height =, items = { ... }, columns = 3, rows = 2,
                  cell = function(item, width, height, index) return widget end,
                  page = 1, on_page_change = function(n) end }
    Kit.paginate(heights, available [, keep_with_next])   -- the maths, for tests

ROWS (for Kit.List, a page's `rows`, or anywhere if you pass `width`)
    Kit.row{ title =, subtitle =, value =, icon =, chevron = true, on_tap = function(row) end, on_hold = }
    Kit.toggleRow{ title =, subtitle =, checked_func = function() return bool end,
                   on_change = function(checked, row) end }
    Kit.stepper{ title =, subtitle =, value_func =, min =, max =, step = 1,
                 on_change = function(value, row) end, format = function(value) return text end }
    Kit.choiceRow{ title =, subtitle =, items = { { text, value }, ... }, value_func =,
                   on_choose = function(value, row) end }
    Kit.sectionHeader(text)
    Kit.textRow(text)             -- wrapped explanation
    Every row has row:update() to draw itself again. `value` and `title` may be functions.

BUTTONS
    Kit.button{ text =, icon =, on_tap = function(button) end, primary = true, enabled = true, width = }
    Kit.buttonRow{ width =, { text =, on_tap = }, { text =, on_tap =, primary = true } }
    Kit.tappable{ widget, on_tap =, on_hold = }   -- make any widget react to touch

DIALOGS (each is its own small window with big buttons)
    Kit.message(text)                           -- one sentence, OK
    Kit.error(what_happened, what_to_do)        -- always both halves
    Kit.confirm{ text =, ok_text =, cancel_text =, on_ok =, on_cancel = }
    Kit.choice{ title =, items = { { text, value }, ... }, value =, on_choose = function(value) end }
    Kit.sheet{ title =, items = { { text =, icon =, on_tap =, enabled = }, ... } }
    Kit.input{ title =, hint =, text =, password = true, on_done = function(text) end }
    local busy = Kit.busy(text) ... busy:close()
    Kit.Panel:new{ title =, position = "center" | "top" | "bottom",
                   build = function(panel, width, max_height) return widget end,
                   close_text = _("Close") }:show()      -- the window all of the above use

COVERS
    Kit.cover{ file = path, width =, height = }            -- a book on this device
    Kit.cover{ book = { title =, authors = }, image = path_to_picture, width =, height = }
    Never waits: shows the cached cover, or a grey placeholder with the title while the
    cover is fetched in the background, then redraws itself.
    Kit.bookInfo(file)            -- cached title/authors/series/description, or nil

REFRESH
    Kit.refresh(kind, region)     -- kind: "ui" (default), "fast", "full", or "page"
    "page" is for turning a page or switching screens: every Nth one becomes a full
    refresh (N is KOReader's "full refresh every N pages" setting, else 6).
    `region` is a Geom, a widget (its place on screen), or nil for the whole screen.

EXAMPLE: a settings-style page
    Kit.push(Kit.Page:new{
        title = _("Display"),
        rows = function(page)
            return {
                Kit.sectionHeader(_("Light")),
                Kit.stepper{
                    title = _("Brightness"), subtitle = _("How bright the screen light is."),
                    value_func = function() return powerd:frontlightIntensity() end,
                    min = 0, max = powerd.fl_max,
                    on_change = function(v) powerd:setIntensity(v) end,
                },
                Kit.toggleRow{
                    title = _("Dark mode"), subtitle = _("White text on a black background."),
                    checked_func = function() return G_reader_settings:isTrue("night_mode") end,
                    on_change = function(on) UIManager:broadcastEvent(Event:new("SetNightMode", on)) end,
                },
                Kit.choiceRow{
                    title = _("Text size"), subtitle = _("Size of text in menus and lists."),
                    items = { { _("Small"), 0.85 }, { _("Normal"), 1 }, { _("Large"), 1.25 } },
                    value_func = Kit.scale,
                    on_choose = function(v) Kit.setScale(v) end,
                },
                Kit.row{ title = _("About this Kindle"), chevron = true,
                         on_tap = function() Kit.push(about_page()) end },
                Kit.textRow(_("Changes are saved as you make them.")),
            }
        end,
    })
--]]

local Blitbuffer = require("ffi/blitbuffer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RectSpan = require("ui/widget/rectspan")
local RenderImage = require("ui/renderimage")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TopContainer = require("ui/widget/container/topcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")
local T = require("ffi/util").template
local _ = require("gettext")
local Screen = Device.screen

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

local Kit = {
    TOUCH_MM = 9,
    SCALE_MIN = 0.85,
    SCALE_MAX = 1.5,
    -- Font sizes in KOReader's units (they already follow the screen size).
    FONT_SIZES = { title = 25, heading = 22, body = 21, small = 18 },
    DEFAULT_FULL_REFRESH = 6,
    ICON_DIR = "resources/khome/icons",
    LOGO = "resources/khome/logo.svg",
}

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

-- ----------------------------------------------------------------------------
-- Sizes and text

function Kit.clampScale(n)
    n = tonumber(n) or 1
    return max(Kit.SCALE_MIN, min(Kit.SCALE_MAX, n))
end

function Kit.scale()
    if not Kit._scale then
        Kit._scale = Kit.clampScale(G_reader_settings:readSetting("khome_ui_scale"))
    end
    return Kit._scale
end

--- Change the size of the whole interface. Open screens are told with the event KhomeUIScaleChanged.
function Kit.setScale(n)
    n = Kit.clampScale(n)
    if n == Kit._scale then return n end
    Kit._scale = n
    G_reader_settings:saveSetting("khome_ui_scale", n)
    UIManager:broadcastEvent(Event:new("KhomeUIScaleChanged", n))
    return n
end

-- Dots per inch of the real screen. A DPI the user chose in KOReader makes things
-- bigger, never smaller than the real thing.
function Kit.dpi()
    return max(tonumber(Device.display_dpi) or 0, Screen:getDPI())
end

function Kit.mm(mm, dpi)
    return ceil(mm * (dpi or Kit.dpi()) / 25.4)
end

--- Pixels of a touch target: 9 mm, larger when the interface is scaled up, never smaller.
function Kit.touch_size(dpi)
    return Kit.mm(Kit.TOUCH_MM * max(1, Kit.scale()), dpi)
end

function Kit.pad()
    return max(4, floor(Kit.mm(2) * Kit.scale() + 0.5))
end

function Kit.fontSize(role)
    local base = Kit.FONT_SIZES[role] or Kit.FONT_SIZES.body
    return max(8, floor(base * Kit.scale() + 0.5))
end

function Kit.face(role)
    return Font:getFace("cfont", Kit.fontSize(role))
end

--- A piece of text. One line (cut with "…" at opts.width) unless opts.wrap is set.
function Kit.text(text, role, opts)
    opts = opts or {}
    role = role or "body"
    local bold = opts.bold
    if bold == nil then bold = role == "title" or role == "heading" end
    text = tostring(text or "")
    if not opts.wrap then
        return TextWidget:new{
            text = text, face = opts.face or Kit.face(role), bold = bold,
            max_width = opts.width, fgcolor = opts.color or BLACK,
        }
    end
    local args = {
        text = text, face = opts.face or Kit.face(role), bold = bold,
        width = opts.width or Screen:getWidth(), alignment = opts.align or "left",
        fgcolor = opts.color or BLACK, bgcolor = opts.bgcolor or WHITE,
    }
    local box = TextBoxWidget:new(args)
    if opts.max_lines and box:getAllLineCount() > opts.max_lines then
        local line_height = box:getLineHeight()
        box:free()
        args.height = line_height * opts.max_lines
        args.height_adjust = true
        args.height_overflow_show_ellipsis = true
        box = TextBoxWidget:new(args)
    end
    return box
end

local icon_paths = {}

--- An icon by name: khome's own (resources/khome/icons) first, then KOReader's.
function Kit.icon(name, size, opts)
    size = size or floor(Kit.touch_size() * 0.45)
    local args = { width = size, height = size, alpha = false }
    if opts then for k, v in pairs(opts) do args[k] = v end end
    local path = icon_paths[name]
    if path == nil then
        path = Kit.ICON_DIR .. "/" .. name .. ".svg"
        if lfs.attributes(path, "mode") ~= "file" then path = false end
        icon_paths[name] = path
    end
    if path then args.file = path else args.icon = name end
    return IconWidget:new(args)
end

local function line(width, thickness, color)
    return LineWidget:new{
        dimen = Geom:new{ w = width, h = thickness or Size.line.medium },
        background = color or BLACK,
    }
end
Kit.line = line

local function inside(pos, d)
    return pos and d and pos.x >= d.x and pos.x < d.x + d.w and pos.y >= d.y and pos.y < d.y + d.h
end

-- ----------------------------------------------------------------------------
-- Refresh policy

Kit._page_changes = 0
Kit._panels = {}

function Kit.fullRefreshEvery()
    local n = UIManager.getRefreshRate and UIManager:getRefreshRate()
    n = tonumber(n) or Kit.DEFAULT_FULL_REFRESH
    return n
end

--- Count one page change; true when this one should be a full refresh.
function Kit.notePageChange(every)
    every = every or Kit.fullRefreshEvery()
    if every <= 0 then return false end -- "never" in KOReader's setting
    Kit._page_changes = Kit._page_changes + 1
    if Kit._page_changes >= every then
        Kit._page_changes = 0
        return true
    end
    return false
end

--- Repaint khome's windows and refresh the screen: gently for small changes, fully now and then.
function Kit.refresh(kind, region)
    local mode = kind or "ui"
    if mode == "page" then
        if Kit.notePageChange() then
            mode, region = "full", nil
        else
            mode = "ui"
        end
    elseif mode == "full" then
        Kit._page_changes = 0
        region = nil
    end
    -- Everything above the lowest khome window is painted again by UIManager.
    local base = (Kit.host and Kit.host.shown and Kit.host) or Kit._standalone_host or Kit._panels[1] or "all"
    if region and region.paintTo then
        local widget = region
        UIManager:setDirty(base, function()
            return mode, widget.screen_dimen or widget.dimen
        end)
    else
        UIManager:setDirty(base, mode, region)
    end
end

-- A short flash under the finger, then the action (as KOReader's own buttons do).
function Kit.feedback(widget, callback)
    local d = widget.dimen
    if not d or d.w == 0 or d.h == 0 or G_reader_settings:isFalse("flash_ui") then
        return callback()
    end
    local x, y, w, h = d.x, d.y, d.w, d.h
    local region = Geom:new{ x = x, y = y, w = w, h = h }
    Screen.bb:invertRect(x, y, w, h)
    UIManager:setDirty(nil, "fast", region)
    UIManager:forceRePaint()
    UIManager:yieldToEPDC()
    Screen.bb:invertRect(x, y, w, h)
    UIManager:setDirty(nil, "fast", region)
    return callback()
end

-- ----------------------------------------------------------------------------
-- Touch: one base for everything that can be tapped

local Tappable = InputContainer:extend{
    on_tap = nil,
    on_hold = nil,
    enabled = true,
}

function Tappable:init()
    self:setupTouch()
    if self[1] and not self.dimen then
        local size = self[1]:getSize()
        self.dimen = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
    end
end

function Tappable:setupTouch()
    if not Device:isTouchDevice() then return end
    local range = function() return self.dimen end
    self.ges_events = {
        KitTap = { GestureRange:new{ ges = "tap", range = range } },
        KitHold = { GestureRange:new{ ges = "hold", range = range } },
    }
end

function Tappable:isEnabled()
    local enabled = self.enabled
    if type(enabled) == "function" then enabled = enabled() end
    return enabled ~= false
end

function Tappable:onKitTap(_arg, ges)
    if not self.on_tap or not ges or not inside(ges.pos, self.dimen) then return false end
    if self:isEnabled() then
        Kit.feedback(self, function() self.on_tap(self) end)
    end
    return true
end

function Tappable:onKitHold(_arg, ges)
    if not ges or not inside(ges.pos, self.dimen) then return false end
    if not self.on_hold then return self.on_tap ~= nil end -- a long press on a button does nothing
    if self:isEnabled() then
        self.on_hold(self)
    end
    return true
end

Kit.Tappable = Tappable

--- Make any widget react to touch: Kit.tappable{ widget, on_tap = , on_hold = }.
function Kit.tappable(spec)
    return Tappable:new(spec)
end

-- ----------------------------------------------------------------------------
-- Buttons

local Button = Tappable:extend{
    text = nil,
    icon = nil,
    primary = false,   -- filled: the main action of a screen
    plain = false,     -- no border (title bars)
    width = nil,       -- natural width if nil
    height = nil,      -- touch size if nil
    role = "body",
    bold = nil,
}

function Button:init()
    self:setupTouch()
    self:build()
end

function Button:build()
    local ts = Kit.touch_size()
    local height = max(self.height or ts, 1)
    local pad = Kit.pad()
    local enabled = self:isEnabled()
    local border = self.plain and 0 or Size.border.thick
    local fg = self.primary and WHITE or BLACK
    if not enabled then fg = Blitbuffer.COLOR_DARK_GRAY end
    local bold = self.bold
    if bold == nil then bold = self.primary or self.plain end

    local icon_size = min(floor(height * 0.5), floor(ts * 0.5))
    local fixed = 2 * border + 2 * pad
    local max_text = self.width and max(1, self.width - fixed - (self.icon and (icon_size + pad) or 0)) or nil
    local content = HorizontalGroup:new{ align = "center" }
    if self.icon then
        table.insert(content, Kit.icon(self.icon, icon_size, {
            invert = self.primary and enabled or nil, dim = not enabled or nil,
        }))
    end
    if self.text and self.text ~= "" then
        if self.icon then table.insert(content, HorizontalSpan:new{ width = floor(pad / 2) }) end
        table.insert(content, Kit.text(self.text, self.role, { bold = bold, color = fg, width = max_text }))
    end
    local width = self.width or max(ts, content:getSize().w + fixed)
    if self[1] then self[1]:free() end
    self[1] = FrameContainer:new{
        width = width, height = height,
        padding = 0, margin = 0, bordersize = border,
        radius = self.plain and 0 or floor(ts / 8),
        color = enabled and BLACK or Blitbuffer.COLOR_GRAY,
        background = (self.primary and enabled) and BLACK or WHITE,
        CenterContainer:new{
            dimen = Geom:new{ w = width - 2 * border, h = height - 2 * border },
            content,
        },
    }
    self.dimen = Geom:new{
        x = self.dimen and self.dimen.x or 0, y = self.dimen and self.dimen.y or 0, w = width, h = height,
    }
end

function Button:getSize()
    return self.dimen
end

function Button:update()
    self:build()
    Kit.refresh("ui", self)
end

Kit.Button = Button

--- A big button. primary = filled (the main action).
function Kit.button(spec)
    return Button:new(spec)
end

--- Buttons side by side, sharing `width` equally.
function Kit.buttonRow(spec)
    local n = #spec
    local gap = Kit.pad()
    local width = spec.width or Screen:getWidth()
    local each = floor((width - gap * (n - 1)) / max(1, n))
    local group = HorizontalGroup:new{ align = "center" }
    for i = 1, n do
        local b = spec[i]
        if i > 1 then table.insert(group, HorizontalSpan:new{ width = gap }) end
        if type(b.paintTo) ~= "function" then
            local args = {}
            for k, v in pairs(b) do args[k] = v end
            args.width = each
            args.height = args.height or spec.height
            b = Button:new(args)
        end
        table.insert(group, b)
    end
    return group
end

-- ----------------------------------------------------------------------------
-- Rows

local Row = Tappable:extend{
    kind = "row",
    spec = nil,
    width = nil,
    separator = true,
}

function Row:init()
    self.spec = self.spec or {}
    if self.spec.on_tap then
        self.on_tap = function() self.spec.on_tap(self) end
    end
    if self.spec.on_hold then
        self.on_hold = function() self.spec.on_hold(self) end
    end
    self.enabled = function()
        local e = self.spec.enabled
        if type(e) == "function" then e = e() end
        return e ~= false
    end
    if self.spec.width then self.width = self.spec.width end
    if self.on_tap or self.on_hold or self.kind ~= "row" then self:setupTouch() end
    if self.width then self:layout(self.width) end
end

local function resolve(v, ...)
    if type(v) == "function" then return v(...) end
    return v
end

function Row:layout(width)
    self.width = width
    if self[1] then self[1]:free() end
    local body = self:build(width)
    if self.separator and self.spec.separator ~= false then
        body = VerticalGroup:new{ align = "left", body, line(width, Size.line.medium, Blitbuffer.COLOR_GRAY) }
    end
    self[1] = body
    local size = body:getSize()
    self.dimen = Geom:new{
        x = self.dimen and self.dimen.x or 0, y = self.dimen and self.dimen.y or 0, w = size.w, h = size.h,
    }
    return self
end

function Row:getSize()
    if not self[1] then self:layout(self.width or Screen:getWidth()) end
    return self.dimen
end

function Row:paintTo(bb, x, y)
    if not self[1] then self:layout(self.width or Screen:getWidth()) end
    self.dimen.x, self.dimen.y = x, y
    self[1]:paintTo(bb, x, y)
end

--- Draw this row again (after its value changed).
function Row:update()
    if not self.width then return end
    self:layout(self.width)
    Kit.refresh("ui", self)
end

-- The left part every row shares: an optional icon, a title and a wrapped explanation.
function Row:textBlock(width)
    local spec = self.spec
    local group = VerticalGroup:new{ align = "left" }
    local enabled = self:isEnabled()
    local title = resolve(spec.title, self)
    if title and title ~= "" then
        table.insert(group, Kit.text(title, "body", {
            width = width, bold = spec.bold, color = not enabled and Blitbuffer.COLOR_DARK_GRAY or nil,
        }))
    end
    local subtitle = resolve(spec.subtitle, self)
    if subtitle and subtitle ~= "" then
        table.insert(group, Kit.text(subtitle, "small", { width = width, wrap = true, max_lines = 3 }))
    end
    return group
end

-- Lay out [icon] text ........ right_widget, at least a touch target tall.
function Row:assemble(width, right)
    local pad = Kit.pad()
    local ts = Kit.touch_size()
    local spec = self.spec
    local right_w = right and (right:getSize().w + pad) or 0
    local left = HorizontalGroup:new{ align = "center", HorizontalSpan:new{ width = pad } }
    local icon_w = 0
    if spec.icon then
        local icon = type(spec.icon) == "string" and Kit.icon(spec.icon, floor(ts * 0.5)) or spec.icon
        icon_w = icon:getSize().w + pad
        table.insert(left, icon)
        table.insert(left, HorizontalSpan:new{ width = pad })
    end
    local text_w = max(1, width - 2 * pad - icon_w - right_w)
    local text = self:textBlock(text_w)
    table.insert(left, text)
    local height = max(ts, text:getSize().h + pad, right and right:getSize().h or 0)
    local dimen = Geom:new{ w = width, h = height }
    local group = OverlapGroup:new{
        dimen = dimen:copy(),
        allow_mirroring = false,
        LeftContainer:new{ dimen = dimen:copy(), left },
    }
    if right then
        table.insert(group, RightContainer:new{
            dimen = dimen:copy(),
            HorizontalGroup:new{ align = "center", right, HorizontalSpan:new{ width = pad } },
        })
    end
    return group
end

function Row:build(width)
    local spec = self.spec
    local pad = Kit.pad()
    local right
    local value = resolve(spec.value, self)
    if (value ~= nil and value ~= "") or spec.chevron then
        right = HorizontalGroup:new{ align = "center" }
        if value ~= nil and value ~= "" then
            table.insert(right, Kit.text(value, "body", { width = floor(width * 0.45) }))
        end
        if spec.chevron then
            if #right > 0 then table.insert(right, HorizontalSpan:new{ width = floor(pad / 2) }) end
            table.insert(right, Kit.icon("chevron.right", floor(Kit.touch_size() * 0.4)))
        end
    end
    return self:assemble(width, right)
end

Kit.Row = Row

function Kit.row(spec)
    return Row:new{ spec = spec }
end

-- A switch: filled with the knob on the right when on.
local function switch(checked)
    local ts = Kit.touch_size()
    local border = Size.border.thick
    local h = floor(ts * 0.5)
    local w = floor(ts * 0.95)
    local knob = h - 2 * border - 2 * Size.padding.small
    local inner = Geom:new{ w = w - 2 * border - 2 * Size.padding.small, h = h - 2 * border }
    local knob_widget = FrameContainer:new{
        width = knob, height = knob, padding = 0, margin = 0, bordersize = 0,
        radius = floor(knob / 2), background = checked and WHITE or BLACK,
        RectSpan:new{ width = knob, height = knob },
    }
    local holder = checked and RightContainer or LeftContainer
    return FrameContainer:new{
        width = w, height = h, margin = 0, bordersize = border, radius = floor(h / 2),
        padding = 0, padding_left = Size.padding.small, padding_right = Size.padding.small,
        background = checked and BLACK or WHITE,
        holder:new{ dimen = inner, knob_widget },
    }
end

local ToggleRow = Row:extend{ kind = "toggle" }

function ToggleRow:init()
    Row.init(self)
    self.on_tap = function()
        local checked = not self.spec.checked_func()
        if self.spec.on_change then self.spec.on_change(checked, self) end
        self:update()
    end
end

function ToggleRow:build(width)
    local checked = self.spec.checked_func() and true or false
    local right = HorizontalGroup:new{
        align = "center",
        Kit.text(checked and _("On") or _("Off"), "body", { bold = checked }),
        HorizontalSpan:new{ width = Kit.pad() },
        switch(checked),
    }
    return self:assemble(width, right)
end

function Kit.toggleRow(spec)
    return ToggleRow:new{ spec = spec }
end

local StepperRow = Row:extend{ kind = "stepper" }

function StepperRow:init()
    Row.init(self)
    self.on_tap = nil -- only the two buttons act
end

function StepperRow:step(direction)
    local spec = self.spec
    local lo, hi = resolve(spec.min) or 0, resolve(spec.max) or 100
    local value = tonumber(spec.value_func()) or lo
    local new = max(lo, min(hi, value + direction * (spec.step or 1)))
    if new == value then return end
    if spec.on_change then spec.on_change(new, self) end
    self:update()
end

function StepperRow:build(width)
    local spec = self.spec
    local ts = Kit.touch_size()
    local lo, hi = resolve(spec.min) or 0, resolve(spec.max) or 100
    local value = tonumber(spec.value_func()) or lo
    local text = spec.format and spec.format(value) or tostring(value)
    local value_w = floor(ts * 1.2)
    local right = HorizontalGroup:new{
        align = "center",
        Button:new{
            text = "–", role = "title", bold = true, width = ts, height = ts,
            enabled = value > lo, on_tap = function() self:step(-1) end,
        },
        CenterContainer:new{
            dimen = Geom:new{ w = value_w, h = ts },
            Kit.text(text, "body", { bold = true, width = value_w }),
        },
        Button:new{
            text = "+", role = "title", bold = true, width = ts, height = ts,
            enabled = value < hi, on_tap = function() self:step(1) end,
        },
    }
    return self:assemble(width, right)
end

--- A value with big − and + buttons (no dragging).
function Kit.stepper(spec)
    return StepperRow:new{ spec = spec }
end

local function itemText(items, value)
    for _i, item in ipairs(items) do
        if item[2] == value then return item[1] end
    end
end

--- A row that shows the current choice and opens Kit.choice when tapped.
function Kit.choiceRow(spec)
    local row
    row = Row:new{ spec = {
        title = spec.title, subtitle = spec.subtitle, icon = spec.icon, chevron = true, enabled = spec.enabled,
        value = function() return itemText(spec.items, spec.value_func()) or "" end,
        on_tap = function()
            Kit.choice{
                title = spec.title, items = spec.items, value = spec.value_func(),
                on_choose = function(value)
                    if spec.on_choose then spec.on_choose(value, row) end
                    row:update()
                end,
            }
        end,
    } }
    return row
end

local HeaderRow = Row:extend{ kind = "header", separator = false }

function HeaderRow:init()
    self.spec = self.spec or {}
    if self.width then self:layout(self.width) end
end

function HeaderRow:build(width)
    local pad = Kit.pad()
    return VerticalGroup:new{
        align = "left",
        VerticalSpan:new{ width = pad },
        HorizontalGroup:new{
            HorizontalSpan:new{ width = pad },
            Kit.text(self.spec.text, "heading", { width = width - 2 * pad }),
        },
        VerticalSpan:new{ width = floor(pad / 2) },
        line(width, Size.line.thick),
    }
end

function Kit.sectionHeader(text)
    local row = HeaderRow:new{ spec = { text = text } }
    row.keep_with_next = true
    return row
end

local TextRow = Row:extend{ kind = "text", separator = false }

function TextRow:init()
    self.spec = self.spec or {}
    if self.width then self:layout(self.width) end
end

function TextRow:build(width)
    local pad = Kit.pad()
    return VerticalGroup:new{
        align = "left",
        VerticalSpan:new{ width = pad },
        HorizontalGroup:new{
            HorizontalSpan:new{ width = pad },
            Kit.text(self.spec.text, self.spec.role or "body", {
                width = width - 2 * pad, wrap = true, align = self.spec.align,
            }),
        },
        VerticalSpan:new{ width = pad },
    }
end

-- The khome logo with the name under it, centred: for the welcome and About screens.
local LogoRow = Row:extend{ kind = "logo", separator = false }

function LogoRow:init()
    self.spec = self.spec or {}
    if self.width then self:layout(self.width) end
end

function LogoRow:build(width)
    local pad = Kit.pad()
    local group = VerticalGroup:new{
        align = "center",
        VerticalSpan:new{ width = pad },
        Kit.logo(self.spec.size),
    }
    if self.spec.text then
        table.insert(group, VerticalSpan:new{ width = floor(pad / 2) })
        table.insert(group, Kit.text(self.spec.text, "title"))
    end
    table.insert(group, VerticalSpan:new{ width = pad })
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = group:getSize().h }, group }
end

--- The khome logo (a house with an open book), `size` pixels square. Default: about 18 mm.
function Kit.logo(size)
    size = size or Kit.mm(18)
    if lfs.attributes(Kit.LOGO, "mode") == "file" then
        return IconWidget:new{ file = Kit.LOGO, width = size, height = size, alpha = false }
    end
    return Kit.icon("home", size)
end

--- A centred logo with optional text under it. `opts`: { text =, size = }
function Kit.logoRow(opts)
    return LogoRow:new{ spec = opts or {}, width = opts and opts.width }
end

--- Wrapped explanatory text. `opts`: { role = "small", align = "center", width = }
function Kit.textRow(text, opts)
    local spec = { text = text }
    if opts then for k, v in pairs(opts) do spec[k] = v end end
    return TextRow:new{ spec = spec, width = spec.width }
end

-- A round mark for Kit.choice.
local function radio(checked)
    local size = floor(Kit.touch_size() * 0.42)
    local border = Size.border.thick
    local dot = max(2, size - 2 * border - 2 * floor(size / 6))
    local centre = checked and FrameContainer:new{
        width = dot, height = dot, padding = 0, margin = 0, bordersize = 0,
        radius = floor(dot / 2), background = BLACK,
        RectSpan:new{ width = dot, height = dot },
    } or RectSpan:new{ width = dot, height = dot }
    return FrameContainer:new{
        width = size, height = size, padding = 0, margin = 0, bordersize = border,
        radius = floor(size / 2), background = WHITE,
        CenterContainer:new{ dimen = Geom:new{ w = size - 2 * border, h = size - 2 * border }, centre },
    }
end

-- ----------------------------------------------------------------------------
-- Paged lists and grids

--- Split rows into pages. `heights[i]` is the height of row i, `available` the page
-- height. `keep_with_next[i]` keeps row i (a section header) with the row after it.
-- Returns { { first, last }, ... }; always at least one page.
function Kit.paginate(heights, available, keep_with_next)
    local pages = {}
    local first, used = 1, 0
    local n = #heights
    for i = 1, n do
        local h = heights[i]
        if i > first and used + h > available then
            local last = i - 1
            if keep_with_next and keep_with_next[last] and last > first then
                last = last - 1
            end
            pages[#pages + 1] = { first, last }
            first = last + 1
            used = 0
            for j = first, i - 1 do used = used + heights[j] end
        end
        used = used + h
    end
    if first <= n or #pages == 0 then
        pages[#pages + 1] = { first, n }
    end
    return pages
end

function Kit.pageCount(n_items, per_page)
    return max(1, ceil(n_items / max(1, per_page)))
end

--- First and last item on `page` (1-based; the page is clamped into range).
function Kit.pageRange(page, per_page, n_items)
    local pages = Kit.pageCount(n_items, per_page)
    page = max(1, min(pages, page or 1))
    local first = (page - 1) * per_page + 1
    return first, min(n_items, first + per_page - 1), page, pages
end

function Kit.pagerHeight()
    return Kit.touch_size() + Size.line.medium
end

-- "‹ Previous   Page 2 of 7   Next ›"
function Kit.pager(spec)
    local width = spec.width
    local ts = Kit.touch_size()
    local button_w = floor(width * 0.34)
    local dimen = Geom:new{ w = width, h = ts }
    return VerticalGroup:new{
        align = "left",
        line(width, Size.line.medium),
        OverlapGroup:new{
            dimen = dimen:copy(),
            allow_mirroring = false,
            LeftContainer:new{ dimen = dimen:copy(), Button:new{
                text = _("Previous"), icon = "chevron.left", plain = true, width = button_w, height = ts,
                enabled = spec.page > 1, on_tap = spec.on_prev,
            } },
            CenterContainer:new{ dimen = dimen:copy(), Kit.text(
                T(_("Page %1 of %2"), spec.page, spec.pages), "small", { width = width - 2 * button_w }) },
            RightContainer:new{ dimen = dimen:copy(), Button:new{
                text = _("Next"), icon = "chevron.right", plain = true, width = button_w, height = ts,
                enabled = spec.page < spec.pages, on_tap = spec.on_next,
            } },
        },
    }
end

-- What List and Grid share: the current page, swipes, the pager.
local Paged = InputContainer:extend{
    width = nil,
    height = nil,
    page = 1,
    pages = 1,
    on_page_change = nil,
}

function Paged:setupPaging()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    if Device:isTouchDevice() then
        self.ges_events = {
            KitSwipe = { GestureRange:new{ ges = "swipe", range = function() return self.dimen end } },
        }
    end
end

function Paged:getSize()
    return self.dimen
end

function Paged:turn(delta)
    local new = max(1, min(self.pages, self.page + delta))
    if new == self.page then return false end
    self.page = new
    self:showPage()
    if self.on_page_change then self.on_page_change(new) end
    Kit.refresh("page", self)
    return true
end

function Paged:onKitSwipe(_arg, ges)
    if not ges or not inside(ges.pos, self.dimen) then return false end
    if ges.direction == "west" or ges.direction == "north" then
        self:turn(1)
        return true
    elseif ges.direction == "east" or ges.direction == "south" then
        self:turn(-1)
        return true
    end
    return false
end

-- Sent by the shell for the page-turn keys.
function Paged:onKitPageTurn(delta)
    self:turn(delta)
    return true
end

function Paged:pagerWidget()
    return Kit.pager{
        width = self.width, page = self.page, pages = self.pages,
        on_prev = function() self:turn(-1) end,
        on_next = function() self:turn(1) end,
    }
end

-- Put `content` above the pager (if there is more than one page) in a box of our size.
function Paged:frame(content)
    local body_h = self.height - (self.pages > 1 and Kit.pagerHeight() or 0)
    local group = VerticalGroup:new{
        align = "left",
        TopContainer:new{ dimen = Geom:new{ w = self.width, h = body_h }, content },
    }
    if self.pages > 1 then table.insert(group, self:pagerWidget()) end
    return group
end

local List = Paged:extend{
    rows = nil,
}

function List:init()
    self.rows = self.rows or {}
    self:setupPaging()
    local heights, keep = {}, {}
    for i, row in ipairs(self.rows) do
        if row.layout then row:layout(self.width) end
        heights[i] = row:getSize().h
        keep[i] = row.keep_with_next
    end
    self.page_ranges = Kit.paginate(heights, self.height, keep)
    if #self.page_ranges > 1 then
        self.page_ranges = Kit.paginate(heights, self.height - Kit.pagerHeight(), keep)
    end
    self.pages = #self.page_ranges
    self.page = max(1, min(self.pages, self.page or 1))
    self:showPage()
end

function List:showPage()
    local range = self.page_ranges[self.page]
    local group = VerticalGroup:new{ align = "left" }
    for i = range[1], range[2] do
        table.insert(group, self.rows[i])
    end
    -- Rows live in self.rows and are freed with the list; the old page's containers hold nothing else.
    self[1] = self:frame(group)
end

function List:free()
    for _i, row in ipairs(self.rows) do
        if row.free then row:free() end
    end
end

Kit.List = List

local Grid = Paged:extend{
    items = nil,
    columns = 3,
    rows = 2,
    cell = nil,       -- function(item, width, height, index) -> widget
    empty_text = nil,
}

function Grid:init()
    self.items = self.items or {}
    self:setupPaging()
    self.columns = max(1, self.columns)
    self.rows = max(1, self.rows)
    self.per_page = self.columns * self.rows
    self.pages = Kit.pageCount(#self.items, self.per_page)
    self.page = max(1, min(self.pages, self.page or 1))
    self:showPage()
end

function Grid:showPage()
    if self[1] then self[1]:free() end
    local body_h = self.height - (self.pages > 1 and Kit.pagerHeight() or 0)
    local cell_w = floor(self.width / self.columns)
    local cell_h = floor(body_h / self.rows)
    local first, last = Kit.pageRange(self.page, self.per_page, #self.items)
    local group = VerticalGroup:new{ align = "left" }
    local row
    for i = first, last do
        if (i - first) % self.columns == 0 then
            row = HorizontalGroup:new{ align = "top" }
            table.insert(group, row)
        end
        local widget = self.cell(self.items[i], cell_w, cell_h, i)
        table.insert(row, CenterContainer:new{ dimen = Geom:new{ w = cell_w, h = cell_h }, widget })
    end
    if #self.items == 0 and self.empty_text then
        group = CenterContainer:new{
            dimen = Geom:new{ w = self.width, h = body_h },
            Kit.text(self.empty_text, "body", { wrap = true, align = "center", width = self.width - 4 * Kit.pad() }),
        }
    end
    self[1] = self:frame(group)
end

Kit.Grid = Grid

-- ----------------------------------------------------------------------------
-- Pages and the page stack

local Page = WidgetContainer:extend{
    title = "",
    right = nil,     -- { text = , icon = , on_tap = function(page) end }
    rows = nil,      -- table of rows, or function(page) returning one
    build = nil,     -- function(page, width, height) returning a widget
    footer = nil,    -- function(page, width) returning a widget
    on_close = nil,
    back_text = nil,
}

function Page:titleBar(width)
    local ts = Kit.touch_size()
    local pad = Kit.pad()
    local dimen = Geom:new{ w = width, h = ts }
    local back = Button:new{
        text = self.back_text or _("Back"), icon = "chevron.left", plain = true, height = ts,
        on_tap = function() Kit.pop() end,
    }
    local side = back:getSize().w
    local bar = OverlapGroup:new{
        dimen = dimen:copy(),
        allow_mirroring = false,
        LeftContainer:new{ dimen = dimen:copy(), back },
    }
    if self.right then
        local spec = self.right
        local action = Button:new{
            text = spec.text, icon = spec.icon, plain = true, height = ts,
            enabled = spec.enabled, on_tap = function() spec.on_tap(self) end,
        }
        side = max(side, action:getSize().w)
        table.insert(bar, RightContainer:new{ dimen = dimen:copy(), action })
    end
    table.insert(bar, CenterContainer:new{
        dimen = dimen:copy(),
        Kit.text(resolve(self.title, self) or "", "title", { width = max(1, width - 2 * side - 2 * pad) }),
    })
    return VerticalGroup:new{ align = "left", bar, line(width, Size.line.thick) }
end

--- Build the page for a place of this size (the shell calls this).
function Page:layout(width, height)
    self.width, self.height = width, height
    local keep_page = self.list and self.list.page or self.list_page
    if self[1] then self[1]:free() end
    self.list = nil
    local bar = self:titleBar(width)
    local footer = self.footer and self.footer(self, width)
    local content_h = height - bar:getSize().h - (footer and footer:getSize().h or 0)
    local content
    if self.rows then
        self.list = List:new{
            width = width, height = content_h, rows = resolve(self.rows, self), page = keep_page,
        }
        content = self.list
    elseif self.build then
        content = self.build(self, width, content_h)
    end
    local group = VerticalGroup:new{
        align = "left",
        bar,
        TopContainer:new{
            dimen = Geom:new{ w = width, h = content_h },
            content or RectSpan:new{ width = width, height = content_h },
        },
    }
    if footer then table.insert(group, footer) end
    self[1] = group
    self.dimen = Geom:new{ x = 0, y = 0, w = width, h = height }
    return self
end

function Page:getSize()
    return self.dimen
end

function Page:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self[1]:paintTo(bb, x, y)
end

--- Build the page again after something changed, staying on the same list page.
function Page:update()
    if not self.width then return end
    self:layout(self.width, self.height)
    Kit.refresh("ui", self)
end

Kit.Page = Page

-- What a widget that shows pages (the shell, or the stand-in below) needs. The host
-- keeps `self.pages` and implements pagesChanged(), which shows the top page.
local PageHost = {}

function PageHost:pushPage(page)
    self.pages = self.pages or {}
    table.insert(self.pages, page)
    self:pagesChanged("push", page)
    return page
end

function PageHost:popPage()
    self.pages = self.pages or {}
    local page = table.remove(self.pages)
    if not page then return nil end
    if page.on_close then page.on_close(page) end
    self:pagesChanged("pop", page)
    if page.free then page:free() end
    return page
end

function PageHost:topPage()
    return self.pages and self.pages[#self.pages]
end

function PageHost:clearPages()
    local pages = self.pages or {}
    self.pages = {}
    for i = #pages, 1, -1 do
        local page = pages[i]
        if page.on_close then page.on_close(page) end
        if page.free then page:free() end
    end
end

Kit.PageHost = PageHost

--- A swipe to the right that starts at the left edge means Back.
function Kit.isBackSwipe(ges)
    if not ges or ges.ges ~= "swipe" or ges.direction ~= "east" or not ges.pos then return false end
    return ges.pos.x <= max(Kit.touch_size() * 0.6, Screen:getWidth() * 0.06)
end

-- Pages still work when the shell is not on screen (inside a book, in tests): they
-- get a plain full-screen window of their own.
local StandaloneHost = InputContainer:extend{
    name = "khomekit_pages",
    covers_fullscreen = true,
}
for k, v in pairs(PageHost) do StandaloneHost[k] = v end

function StandaloneHost:init()
    self.pages = {}
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:hasKeys() then
        self.key_events.KitBack = { { Device.input.group.Back } }
    end
end

function StandaloneHost:pagesChanged()
    local page = self:topPage()
    if not page then
        Kit._standalone_host = nil
        UIManager:close(self, "ui")
        return
    end
    page:layout(self.dimen.w, self.dimen.h)
    self[1] = FrameContainer:new{
        width = self.dimen.w, height = self.dimen.h,
        padding = 0, margin = 0, bordersize = 0, background = WHITE,
        page,
    }
    UIManager:setDirty(self, "ui")
end

function StandaloneHost:handleEvent(event)
    if event.handler == "onGesture" and Kit.isBackSwipe(event.args[1]) then
        self:popPage()
        return true
    end
    return InputContainer.handleEvent(self, event)
end

function StandaloneHost:onKitBack()
    self:popPage()
    return true
end

function StandaloneHost:onCloseWidget()
    if Kit._standalone_host == self then Kit._standalone_host = nil end
    self:clearPages()
end

--- The shell tells the kit it is the place where pages go.
function Kit.setHost(host)
    Kit.host = host
end

function Kit.push(page)
    local host = Kit._standalone_host
    if not host and Kit.host and Kit.host.shown then host = Kit.host end
    if not host then
        host = StandaloneHost:new{}
        Kit._standalone_host = host
        UIManager:show(host)
    end
    host:pushPage(page)
    return page
end

function Kit.pop()
    local host = Kit._standalone_host or Kit.host
    if host then return host:popPage() end
end

-- ----------------------------------------------------------------------------
-- Panels: small windows over the screen (quick settings, messages, sheets)

local Panel = InputContainer:extend{
    name = "khomekit_panel",
    title = nil,
    position = "center",  -- "center", "top", "bottom"
    top_offset = 0,       -- for "top": leave this much of the screen showing above
    width = nil,
    build = nil,          -- function(panel, width, max_height) returning a widget
    close_text = nil,     -- default "Close"; false for no close button
    dismissable = true,   -- a tap outside or the Back key closes it
    on_close = nil,
}

function Panel:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:isTouchDevice() then
        self.ges_events = {
            KitPanelTap = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        }
    end
    if Device:hasKeys() then
        self.key_events.KitPanelBack = { { Device.input.group.Back } }
    end
    self:rebuild()
end

function Panel:rebuild()
    local sw, sh = self.dimen.w, self.dimen.h
    local pad = Kit.pad()
    local ts = Kit.touch_size()
    local border = Size.border.thick
    local width = self.width or (self.position == "center" and floor(sw * 0.9) or sw)
    local inner_w = width - 2 * border - 2 * pad
    local group = VerticalGroup:new{ align = "center" }
    local used = 2 * border + 2 * pad
    if self.title then
        table.insert(group, Kit.text(self.title, "heading", { width = inner_w }))
        table.insert(group, VerticalSpan:new{ width = floor(pad / 2) })
        table.insert(group, line(inner_w, Size.line.thick))
        table.insert(group, VerticalSpan:new{ width = pad })
    end
    local close
    if self.close_text ~= false then
        close = Button:new{
            text = self.close_text or _("Close"), width = inner_w, height = ts,
            on_tap = function() self:close() end,
        }
        used = used + ts + pad
    end
    group:resetLayout()
    used = used + group:getSize().h
    local max_h = max(ts, sh - (self.top_offset or 0) - used - (self.position == "center" and 2 * pad or 0))
    if self.build then
        table.insert(group, self.build(self, inner_w, max_h))
    end
    if close then
        table.insert(group, VerticalSpan:new{ width = pad })
        table.insert(group, close)
    end
    group:resetLayout() -- it was measured above, before it was complete
    if self[1] then self[1]:free() end
    self.frame = FrameContainer:new{
        padding = pad, margin = 0, bordersize = border, background = WHITE,
        radius = self.position == "center" and floor(ts / 8) or 0,
        group,
    }
    if self.position == "top" then
        self[1] = TopContainer:new{
            dimen = self.dimen:copy(),
            VerticalGroup:new{ VerticalSpan:new{ width = self.top_offset or 0 }, self.frame },
        }
    elseif self.position == "bottom" then
        self[1] = BottomContainer:new{ dimen = self.dimen:copy(), self.frame }
    else
        self[1] = CenterContainer:new{ dimen = self.dimen:copy(), self.frame }
    end
end

function Panel:show()
    if self.shown then return self end
    self.shown = true
    table.insert(Kit._panels, self)
    UIManager:show(self, function() return "ui", self.frame.dimen end)
    return self
end

--- Build the panel again (its content changed size or meaning).
function Panel:update()
    local old = self.frame and self.frame.dimen and self.frame.dimen:copy()
    self:rebuild()
    local frame = self.frame
    local base = (Kit.host and Kit.host.shown and Kit.host) or Kit._panels[1] or "all"
    UIManager:setDirty(base, function()
        local region = frame.dimen
        if old and region then region = region:combine(old) end
        return "ui", region
    end)
end

function Panel:close()
    if not self.shown then return end
    self.shown = false
    for i = #Kit._panels, 1, -1 do
        if Kit._panels[i] == self then table.remove(Kit._panels, i) end
    end
    UIManager:close(self, "ui", self.frame and self.frame.dimen)
    if self.on_close then self.on_close(self) end
end

function Panel:onKitPanelTap(_arg, ges)
    if self.dismissable and ges and self.frame.dimen and not inside(ges.pos, self.frame.dimen) then
        self:close()
    end
    return true -- nothing under a panel reacts to touch
end

function Panel:onKitPanelBack()
    if self.dismissable then self:close() end
    return true
end

function Panel:onCloseWidget()
    -- Closed by someone else (UIManager:close): forget it.
    self.shown = false
    for i = #Kit._panels, 1, -1 do
        if Kit._panels[i] == self then table.remove(Kit._panels, i) end
    end
end

Kit.Panel = Panel

--- Close every panel (the shell does this when it goes away).
function Kit.closePanels()
    for i = #Kit._panels, 1, -1 do
        Kit._panels[i]:close()
    end
end

local function messagePanel(text, spec)
    spec = spec or {}
    spec.position = spec.position or "center"
    local extra = spec.build
    spec.build = function(panel, width, max_h)
        local group = VerticalGroup:new{
            align = "center",
            VerticalSpan:new{ width = Kit.pad() },
            Kit.text(text, "body", { wrap = true, align = "center", width = width }),
            VerticalSpan:new{ width = Kit.pad() },
        }
        if extra then table.insert(group, extra(panel, width, max_h)) end
        return group
    end
    return Panel:new(spec):show()
end

--- One sentence of information with an OK button.
function Kit.message(text, opts)
    return messagePanel(text, { close_text = _("OK"), on_close = opts and opts.on_close })
end

--- An error is always two halves: what happened, and what to do about it.
function Kit.errorText(what_happened, what_to_do)
    assert(type(what_happened) == "string" and what_happened ~= "", "Kit.error: say what happened")
    assert(type(what_to_do) == "string" and what_to_do ~= "", "Kit.error: say what to do")
    return what_happened .. " " .. what_to_do
end

function Kit.error(what_happened, what_to_do)
    return messagePanel(Kit.errorText(what_happened, what_to_do), { close_text = _("OK") })
end

function Kit.confirm(spec)
    local panel
    panel = messagePanel(spec.text, {
        close_text = false,
        dismissable = true,
        on_close = function()
            if not panel.confirmed and spec.on_cancel then spec.on_cancel() end
        end,
        build = function(p, width)
            return Kit.buttonRow{
                width = width,
                { text = spec.cancel_text or _("Cancel"), on_tap = function() p:close() end },
                { text = spec.ok_text or _("OK"), primary = true, on_tap = function()
                    p.confirmed = true
                    p:close()
                    if spec.on_ok then spec.on_ok() end
                end },
            }
        end,
    })
    return panel
end

--- A message that stays until you close it: local busy = Kit.busy(text) ... busy:close()
function Kit.busy(text)
    local panel = messagePanel(text, { close_text = false, dismissable = false })
    UIManager:forceRePaint() -- be on screen before the slow thing starts
    return panel
end

--- A sheet of big buttons from the bottom of the screen.
function Kit.sheet(spec)
    return Panel:new{
        title = spec.title,
        position = "bottom",
        close_text = spec.close_text,
        build = function(panel, width)
            local group = VerticalGroup:new{ align = "center" }
            for i, item in ipairs(spec.items) do
                if i > 1 then table.insert(group, VerticalSpan:new{ width = floor(Kit.pad() / 2) }) end
                table.insert(group, Button:new{
                    text = item.text, icon = item.icon, primary = item.primary, enabled = item.enabled,
                    width = width,
                    on_tap = function()
                        panel:close()
                        if item.on_tap then item.on_tap() end
                    end,
                })
            end
            return group
        end,
    }:show()
end

--- Pick one of a few things: big rows with a round mark.
function Kit.choice(spec)
    return Panel:new{
        title = spec.title,
        position = "center",
        close_text = _("Cancel"),
        build = function(panel, width, max_h)
            local rows = {}
            local total = 0
            for _i, item in ipairs(spec.items) do
                local text, value = item[1], item[2]
                local row = Row:new{ spec = {
                    title = text, subtitle = item[3], icon = radio(value == spec.value),
                    bold = value == spec.value,
                    on_tap = function()
                        panel:close()
                        if spec.on_choose then spec.on_choose(value, item) end
                    end,
                } }
                row:layout(width)
                total = total + row:getSize().h
                table.insert(rows, row)
            end
            return List:new{ width = width, height = min(total, max_h), rows = rows }
        end,
    }:show()
end

--- Ask for a line of text (KOReader's keyboard and input box).
function Kit.input(spec)
    local InputDialog = require("ui/widget/inputdialog")
    local ts = Kit.touch_size()
    local dialog
    dialog = InputDialog:new{
        title = spec.title,
        description = spec.subtitle,
        input = spec.text or "",
        input_hint = spec.hint,
        text_type = spec.password and "password" or nil,
        buttons = { {
            {
                text = _("Cancel"), id = "close", height = ts,
                callback = function()
                    UIManager:close(dialog)
                    if spec.on_cancel then spec.on_cancel() end
                end,
            },
            {
                text = spec.ok_text or _("OK"), is_enter_default = true, height = ts,
                callback = function()
                    local text = dialog:getInputText()
                    UIManager:close(dialog)
                    if spec.on_done then spec.on_done(text) end
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

-- ----------------------------------------------------------------------------
-- Covers

-- One queue for every cover on screen (BookInfoManager runs one background job at a
-- time and a new job cancels the old one, so cover widgets must not start their own).
local Covers = {
    waiting = {},     -- file -> { widgets = { [widget] = true } }
    order = {},       -- files in the order they were asked for
    backlog = {},     -- files nobody is looking at yet (the rest of the library)
    tries = {},       -- file -> failed attempts
    listeners = {},   -- function(file, info) called when a file's info arrives
    batch = nil,      -- { files = {...}, started = time }
    paused = false,
    scheduled = false,
    foreign_wait = 0,
    MAX_TRIES = 2,
    BACKLOG_BATCH = 8,
    POLL_S = 1,
    BATCH_TIMEOUT_S = 180,
}
Kit.Covers = Covers

function Covers.manager()
    if Covers._manager then return Covers._manager end
    local now = os.time()
    if Covers._failed_at and now - Covers._failed_at < 10 then return nil end
    local ok, manager = pcall(require, "bookinfomanager")
    if ok and type(manager) == "table" and manager.getBookInfo then
        Covers._manager = manager
        return manager
    end
    Covers._failed_at = now
    return nil
end

-- The size covers are cached at: big enough for the largest cover khome draws.
function Covers.spec()
    local w = floor(min(Screen:getWidth(), Screen:getHeight()) * 0.4)
    return { max_cover_w = w, max_cover_h = floor(w * 1.5) }
end

--- Cached details of a book (title, authors, series, series_index, description,
-- language, pages, has_cover; cover_bb with `with_cover`), or nil when not cached yet.
function Kit.bookInfo(file, with_cover)
    local manager = Covers.manager()
    if not manager then return nil end
    local ok, info = pcall(manager.getBookInfo, manager, file, with_cover)
    if ok then return info end
    logger.warn("khomekit: reading book info failed:", info)
    return nil
end

-- True when the cache has what we want for this book (details and a big enough cover).
function Covers.complete(info)
    if not info then return false end
    if not info.cover_fetched then return false end
    if info.has_cover and not info.ignore_cover then
        local manager = Covers.manager()
        local ok, invalid = pcall(manager.isCachedCoverInvalid, info, Covers.spec())
        if ok and invalid then return false end
    end
    return true
end

function Covers.request(file, widget)
    local entry = Covers.waiting[file]
    if not entry then
        entry = { widgets = {} }
        Covers.waiting[file] = entry
        table.insert(Covers.order, file)
    end
    entry.widgets[widget] = true
    Covers.kick()
end

function Covers.cancel(file, widget)
    local entry = Covers.waiting[file]
    if entry then entry.widgets[widget] = nil end
end

--- Files to fetch details for when nothing on screen is waiting.
function Covers.setBacklog(files)
    Covers.backlog = {}
    for i, file in ipairs(files) do Covers.backlog[i] = file end
    Covers.kick()
end

function Covers.subscribe(fn)
    table.insert(Covers.listeners, fn)
end

function Covers.pause(paused)
    Covers.paused = paused and true or false
    if not Covers.paused then Covers.kick() end
end

function Covers.kick(delay)
    if Covers.scheduled or Covers.paused then return end
    Covers.scheduled = true
    UIManager:scheduleIn(delay or 0.3, Covers.tick)
end

function Covers.resolve(file, info)
    local entry = Covers.waiting[file]
    Covers.waiting[file] = nil
    for i = #Covers.order, 1, -1 do
        if Covers.order[i] == file then table.remove(Covers.order, i) end
    end
    if entry then
        for widget in pairs(entry.widgets) do
            if widget.coverReady then widget:coverReady(info) end
        end
    end
    for _i, fn in ipairs(Covers.listeners) do
        fn(file, info)
    end
end

function Covers.nextBatch()
    local files, seen = {}, {}
    for _i, file in ipairs(Covers.order) do
        local entry = Covers.waiting[file]
        if entry and next(entry.widgets) and not seen[file] then
            seen[file] = true
            files[#files + 1] = file
        end
    end
    -- Forget files whose widgets have all gone.
    for i = #Covers.order, 1, -1 do
        local file = Covers.order[i]
        if not seen[file] then
            Covers.waiting[file] = nil
            table.remove(Covers.order, i)
        end
    end
    local taken = 0
    while taken < Covers.BACKLOG_BATCH and #Covers.backlog > 0 do
        local file = table.remove(Covers.backlog, 1)
        if not seen[file] and (Covers.tries[file] or 0) < Covers.MAX_TRIES
            and not Covers.complete(Kit.bookInfo(file)) then
            seen[file] = true
            files[#files + 1] = file
            taken = taken + 1
        end
    end
    return files
end

function Covers.tick()
    Covers.scheduled = false
    local manager = Covers.manager()
    if not manager or Covers.paused then return end

    local batch = Covers.batch
    if batch then
        local pending = {}
        for _i, file in ipairs(batch.files) do
            local info = Kit.bookInfo(file)
            if Covers.complete(info) then
                Covers.resolve(file, info)
            else
                pending[#pending + 1] = file
            end
        end
        batch.files = pending
        if #pending == 0 then
            Covers.batch = nil
        elseif not manager:isExtractingInBackground()
            or time.to_s(time.since(batch.started)) > Covers.BATCH_TIMEOUT_S then
            -- The job ended (or hung) without these: count the attempt, give up after a few.
            for _i, file in ipairs(pending) do
                Covers.tries[file] = (Covers.tries[file] or 0) + 1
                if Covers.tries[file] >= Covers.MAX_TRIES then
                    Covers.resolve(file, Kit.bookInfo(file))
                elseif not Covers.waiting[file] then
                    table.insert(Covers.backlog, file)
                end
            end
            Covers.batch = nil
        end
    end

    if not Covers.batch then
        if not batch and manager:isExtractingInBackground() and Covers.foreign_wait < 15 then
            -- Someone else's job (the stock file browser): let it finish.
            Covers.foreign_wait = Covers.foreign_wait + 1
            if next(Covers.waiting) or #Covers.backlog > 0 then Covers.kick(Covers.POLL_S) end
            return
        end
        Covers.foreign_wait = 0
        local files = Covers.nextBatch()
        if #files > 0 then
            local spec = Covers.spec()
            local jobs = {}
            for i, file in ipairs(files) do
                jobs[i] = { filepath = file, cover_specs = spec }
            end
            local ok, launched = pcall(manager.extractInBackground, manager, jobs)
            if ok and launched ~= false then
                Covers.batch = { files = files, started = time.now() }
            else
                logger.warn("khomekit: could not start fetching covers")
                for _i, file in ipairs(files) do Covers.resolve(file, nil) end
            end
        end
    end
    if Covers.batch then Covers.kick(Covers.POLL_S) end
end

-- The drawn stand-in for a cover: title and author on grey.
local function placeholder(width, height, title, authors)
    local border = Size.border.default
    local grey = Blitbuffer.COLOR_LIGHT_GRAY
    local pad = max(2, floor(width / 12))
    local inner_w = width - 2 * border - 2 * pad
    local inner_h = height - 2 * border - 2 * pad
    local group = VerticalGroup:new{ align = "center" }
    if width >= Kit.mm(12) and title and title ~= "" then
        -- Text that suits the cover: smaller on small covers.
        local per_px = Screen:scaleBySize(100) / 100
        local size = max(9, min(Kit.fontSize("small"), floor(width / per_px / 8)))
        local face = Font:getFace("cfont", size)
        local title_widget = Kit.text(title, "small", {
            face = face, bold = true, wrap = true, align = "center", width = inner_w, bgcolor = grey,
        })
        local line_h = title_widget:getLineHeight()
        local max_lines = max(1, floor(inner_h * 0.6 / line_h))
        if title_widget:getAllLineCount() > max_lines then
            title_widget:free()
            title_widget = Kit.text(title, "small", {
                face = face, bold = true, wrap = true, align = "center", width = inner_w, bgcolor = grey,
                max_lines = max_lines,
            })
        end
        table.insert(group, title_widget)
        if authors and authors ~= "" and inner_h - title_widget:getSize().h > 2 * line_h then
            table.insert(group, VerticalSpan:new{ width = floor(line_h / 3) })
            table.insert(group, Kit.text((authors:gsub("\n", ", ")), "small", {
                face = face, wrap = true, align = "center", width = inner_w, bgcolor = grey, max_lines = 2,
            }))
        end
    end
    return FrameContainer:new{
        width = width, height = height, padding = 0, margin = 0, bordersize = border, background = grey,
        CenterContainer:new{ dimen = Geom:new{ w = width - 2 * border, h = height - 2 * border }, group },
    }
end
Kit.coverPlaceholder = placeholder

local Cover = WidgetContainer:extend{
    file = nil,     -- a book on this device
    book = nil,     -- { file =, title =, authors = } for the placeholder (and file, if not given)
    image = nil,    -- path of a picture to use as the cover (the store)
    width = nil,
    height = nil,
}

function Cover:init()
    self.book = self.book or {}
    self.file = self.file or self.book.file
    self.width = self.width or floor(Kit.touch_size() * 1.5)
    self.height = self.height or floor(self.width * 1.5)
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self:build(true)
end

-- A picture (a blitbuffer we now own) scaled to fit inside the cover box, with a thin border.
function Cover:framed(bb)
    local border = Size.border.thin
    local max_w, max_h = self.width - 2 * border, self.height - 2 * border
    local w, h = bb:getWidth(), bb:getHeight()
    if w == 0 or h == 0 or max_w < 1 or max_h < 1 then
        bb:free()
        return nil
    end
    local image = ImageWidget:new{ image = bb, scale_factor = min(max_w / w, max_h / h) }
    image:_render()
    local size = image:getSize()
    return FrameContainer:new{
        width = size.w + 2 * border, height = size.h + 2 * border,
        padding = 0, margin = 0, bordersize = border,
        image,
    }
end

function Cover:build(first)
    if self[1] then self[1]:free() end
    local content
    local title, authors = self.book.title, self.book.authors
    if self.image and lfs.attributes(self.image, "mode") == "file" then
        local ok, bb = pcall(RenderImage.renderImageFile, RenderImage, self.image, false)
        if ok and bb then content = self:framed(bb) end
    elseif self.file then
        local info = Kit.bookInfo(self.file, true)
        if info then
            if not info.ignore_meta then
                title = info.title or title
                authors = info.authors or authors
            end
            if info.cover_bb then
                if info.has_cover and not info.ignore_cover then
                    content = self:framed(info.cover_bb)
                else
                    info.cover_bb:free()
                end
            end
        end
        if first and Covers.manager() and not Covers.complete(info) then
            self.waiting = true
            Covers.request(self.file, self)
        end
    end
    if not content then
        if not title or title == "" then
            title = self.file and self.file:gsub(".*/", ""):gsub("%.[^.]+$", "") or ""
        end
        content = placeholder(self.width, self.height, title, authors)
    end
    self[1] = CenterContainer:new{ dimen = Geom:new{ w = self.width, h = self.height }, content }
end

function Cover:getSize()
    return self.dimen
end

function Cover:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self.painted = true
    self[1]:paintTo(bb, x, y)
end

-- The background job has this book's details now.
function Cover:coverReady()
    self.waiting = false
    if self.freed then return end
    self:build(false)
    if self.painted then Kit.refresh("ui", self) end
    if self.on_ready then self.on_ready(self) end
end

function Cover:free(full)
    self.freed = true
    if self.waiting and self.file then
        Covers.cancel(self.file, self)
        self.waiting = false
    end
    WidgetContainer.free(self, full)
end

Kit.Cover = Cover

function Kit.cover(spec)
    return Cover:new(spec)
end

return Kit
