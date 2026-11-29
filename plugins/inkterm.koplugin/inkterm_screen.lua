--[[
InkTerm screen: the full-screen terminal widget.

  local InkTermScreen = require("inkterm_screen")
  local screen = InkTermScreen:new{ on_close = function() end }
  UIManager:show(screen)
  screen:addChars("ls\n")     -- type, as the on-screen keyboard does
  screen:sendKey("up")        -- a named key (see vt.lua, VT.KEYS)
  screen:toggleKeyboard()
  screen:showMenu()
  screen:close()              -- ends the shell

Layout, top to bottom: the character grid, the key row, the on-screen keyboard
(a separate KOReader window; this widget is its `inputbox`).

Drawing: every cell is drawn on its own with RenderText:getGlyph, so glyphs
from fallback fonts stay on the grid. Rows are drawn into an off-screen buffer;
only rows that changed are redrawn and refreshed.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderText = require("ui/rendertext")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VirtualKeyboard = require("ui/widget/virtualkeyboard")
local logger = require("logger")
local time = require("ui/time")
local T = require("ffi/util").template
local N_ = require("gettext").ngettext
local _ = require("gettext")
local Screen = Device.screen

local Keys = require("inkterm_keys")
local Session = require("inkterm_session")
local VT = require("vt")
local View = require("inkterm_view")

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

local TOUCH_MM = 9 -- smallest comfortable touch target on e-ink

local greys = {}
local function grey(v)
    local c = greys[v]
    if not c then
        c = Blitbuffer.Color8(v)
        greys[v] = c
    end
    return c
end

local function now()
    return time.to_s(time.now())
end

local InkTermScreen = InputContainer:extend{
    name = "InkTermScreen",
    covers_fullscreen = true,
    -- The on-screen keyboard is a window above us: this keeps taps on the key
    -- row, swipes and physical keys coming our way while it is shown.
    is_always_active = true,
    font_size = nil,       -- default: saved setting, else View.FONT_DEFAULT
    session_opts = nil,    -- passed to Session.start (e.g. { is_kindle = true })
    session = Session,     -- what starts the shell (replaced in tests)
    on_close = nil,        -- called once the terminal has closed
    show_keyboard = true,  -- start with the on-screen keyboard shown
}

-- ---------------------------------------------------------------- setup

function InkTermScreen:init()
    self.font_size = View.clampFontSize(self.font_size
        or G_reader_settings:readSetting("inkterm_font_size") or View.FONT_DEFAULT)
    self.session_opts = self.session_opts or { is_kindle = Device:isKindle() }
    self.refresher = View.Refresher.new()
    self.pacer = View.Pacer.new()
    self.styles, self.style_count, self.styles_reverse = {}, 0, false
    self.label_widgets = {}
    self._poll_fn = function() self:_poll() end

    -- `parent` is what the keyboard talks to when its height changes or a key closes it.
    self.parent = {
        onKeyboardHeightChanged = function() self:_relayout() end,
        onKeyboardClosed = function() self:_keyboardClosed() end,
    }
    self:_newKeyboard()
    -- Lay out for the keyboard from the start (it is put on screen in onShow),
    -- so the shell starts at its final size.
    self.keyboard_shown = self.show_keyboard and true or false

    self:_measureFont()
    self:_computeLayout()
    self.vt = VT.new(self.rows, self.cols)
    self.view = View.new(self.vt)
    self.keys = Keys.new(self.vt)

    if Device:isTouchDevice() then
        local range = function() return self.dimen end
        self.ges_events = {
            Tap = { GestureRange:new{ ges = "tap", range = range } },
            Hold = { GestureRange:new{ ges = "hold", range = range } },
            Swipe = { GestureRange:new{ ges = "swipe", range = range } },
            Pan = { GestureRange:new{ ges = "pan", range = range } },
            PanRelease = { GestureRange:new{ ges = "pan_release", range = range } },
        }
    end

    self:_startShell()
end

function InkTermScreen:_newKeyboard()
    self.keyboard = VirtualKeyboard:new{ inputbox = self }
    if Device:isTouchDevice() then
        -- With a touch screen the keyboard is tapped, so physical keys (arrows,
        -- Esc...) belong to the shell rather than to moving a focus around it.
        self.keyboard.onKeyPress = function() return false end
        self.keyboard.onKeyRepeat = self.keyboard.onKeyPress
    end
end

function InkTermScreen:_measureFont()
    self.face = Font:getFace("infont", self.font_size)
    local height, ascender = self.face.ftsize:getHeightAndAscender()
    self.cell_h = max(2, ceil(height))
    self.baseline = min(self.cell_h, floor(ascender + 0.5))
    local glyph = RenderText:getGlyph(self.face, 0x4D) -- "M"
    self.cell_w = max(1, floor(((glyph and glyph.ax) or self.cell_h / 2) + 0.5))
    self.glyphs, self.glyphs_bold = {}, {}
end

function InkTermScreen:_touchSize()
    return floor(TOUCH_MM / 25.4 * Screen:getDPI() + 0.5)
end

-- Sizes of everything, from the screen size, the font and whether the keyboard is up.
function InkTermScreen:_computeLayout()
    local w, h = Screen:getWidth(), Screen:getHeight()
    self.width, self.height = w, h
    self.dimen = Geom:new{ x = 0, y = 0, w = w, h = h }

    local touch = self:_touchSize()
    local slots, key_rows = Keys.rowLayout(w, #Keys.ROW, touch)
    self.row_slots = slots
    self.key_h = max(touch, Screen:scaleBySize(48))
    self.keyrow_h = key_rows * self.key_h

    local keyboard_h = self.keyboard_shown and self.keyboard.dimen.h or 0
    self.grid_h = max(self.cell_h, h - self.keyrow_h - keyboard_h)
    self.keyrow_y = self.grid_h

    local pad = Size.padding.small
    self.rows, self.cols = View.gridSize(w - 2 * pad, self.grid_h - 2 * pad, self.cell_w, self.cell_h)
    self.pad_x = max(0, floor((w - self.cols * self.cell_w) / 2))
    self.pad_y = pad

    if self.buf then self.buf:free() end
    self.buf = Blitbuffer.new(w, self.grid_h, Blitbuffer.TYPE_BB8)
    self.buf:fill(Blitbuffer.COLOR_WHITE)
    self:_freeLabels()
end

-- Something changed the space we have (keyboard, font, rotation): fit the
-- terminal and the shell to it and draw everything again.
function InkTermScreen:_relayout()
    self:_computeLayout()
    if self.rows ~= self.vt.rows or self.cols ~= self.vt.cols then
        self.vt:resize(self.rows, self.cols)
        if self.pty then self.pty:resize(self.rows, self.cols) end
    end
    self.view:invalidate()
    self.refresher:reset()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    self:_pollSoon()
end

function InkTermScreen:_startShell()
    if self.pty then
        self.pty:close()
        self.pty = nil
    end
    self.vt = VT.new(self.rows, self.cols, {
        reply = function(s) if self.pty then self.pty:write(s) end end,
    })
    self.view:setVT(self.vt)
    self.keys:setVT(self.vt)
    self.shell_ended = false
    local pty, err = self.session.start(self.rows, self.cols, self.session_opts)
    if not pty then
        logger.warn("InkTerm: could not start a shell:", err)
        self.shell_ended = true
        UIManager:nextTick(function() self:_askRestart(_("The shell could not be started.")) end)
        return false
    end
    self.pty = pty
    self:_pollSoon()
    return true
end

-- ---------------------------------------------------------------- window stack

-- "clear": nothing above us but our keyboard. "toast": only a notification.
-- "covered": a dialog or menu is above us. "hidden": we are not shown.
function InkTermScreen:_topState()
    local toast = false
    for w in UIManager:topdown_widgets_iter() do
        if w == self then
            return toast and "toast" or "clear"
        elseif w == self.keyboard then -- luacheck: ignore 542
            -- ours, and it never overlaps the grid or the key row
        elseif w.toast then
            toast = true
        else
            return "covered"
        end
    end
    return "hidden"
end

function InkTermScreen:_acceptsInput()
    local state = self:_topState()
    return not self.closed and (state == "clear" or state == "toast")
end

-- ---------------------------------------------------------------- drawing the grid

function InkTermScreen:_style(attr)
    local s = self.styles[attr]
    if not s then
        if self.style_count > 4096 then self.styles, self.style_count = {}, 0 end
        local fg, bg, bold, underline = View.greys(attr, self.styles_reverse)
        s = { fg, bg, bold, underline }
        self.styles[attr] = s
        self.style_count = self.style_count + 1
    end
    return s
end

-- What to draw for a character: a glyph, { box = arms } for line drawing, or false.
function InkTermScreen:_glyph(ch, bold)
    local cache = bold and self.glyphs_bold or self.glyphs
    local g = cache[ch]
    if g == nil then
        local cp = View.codepoint(ch)
        if cp < 32 or cp == 127 then
            g = false
        elseif View.BOX[cp] then
            g = { box = View.BOX[cp] }
        else
            local ok, glyph = pcall(RenderText.getGlyph, RenderText, self.face, cp, bold)
            g = (ok and glyph) or false
        end
        cache[ch] = g
    end
    return g
end

function InkTermScreen:_drawBox(arms, x, y, color)
    local cw, ch = self.cell_w, self.cell_h
    local t = max(1, floor(cw / 8))
    local cx, cy = x + floor((cw - t) / 2), y + floor((ch - t) / 2)
    local buf = self.buf
    if arms[1] then buf:paintRect(cx, y, t, cy - y + t, color) end
    if arms[2] then buf:paintRect(cx, cy, t, y + ch - cy, color) end
    if arms[3] then buf:paintRect(x, cy, cx - x + t, t, color) end
    if arms[4] then buf:paintRect(cx, cy, x + cw - cx, t, color) end
end

function InkTermScreen:_drawGlyph(glyph, x, y, color)
    local gbb = glyph.bb
    local gw, gh = gbb:getWidth(), gbb:getHeight()
    if gw == 0 or gh == 0 then return end
    local cw = self.cell_w
    local ax = glyph.ax or cw
    -- A glyph narrower or a little wider than the cell (fallback font, bold) is
    -- centred in it; a really wide one (CJK) may use the next cell too.
    local wide = ax > cw * 1.4
    local gx = x + glyph.l + (wide and 0 or floor((cw - ax) / 2))
    local gy = y + self.baseline - glyph.t
    local left, right = x, min(self.width, x + (wide and 2 * cw or cw))
    local top, bottom = y, y + self.cell_h
    local ox, oy = 0, 0
    if gx < left then ox = left - gx; gx = left end
    if gy < top then oy = top - gy; gy = top end
    local w = min(gw - ox, right - gx)
    local h = min(gh - oy, bottom - gy)
    if w <= 0 or h <= 0 then return end
    self.buf:colorblitFrom(gbb, gx, gy, ox, oy, w, h, color)
end

function InkTermScreen:_drawRow(r)
    local buf, cw, ch, cols = self.buf, self.cell_w, self.cell_h, self.cols
    local x0, y = self.pad_x, self.pad_y + (r - 1) * ch
    local line = self.view:line(r)
    local chars, attrs = line.chars, line.attrs
    local cur_r, cur_c = self.view:cursor()
    local cursor_c = (cur_r == r) and cur_c or 0

    buf:paintRect(0, y, self.width, ch, grey(View.PAPER))

    -- backgrounds, one rectangle per run of equal grey
    local run_start, run_bg = 1, View.PAPER
    for c = 1, cols + 1 do
        local bg = View.PAPER
        if c <= cols then
            local s = self:_style(attrs[c] or 0)
            bg = (c == cursor_c) and s[1] or s[2]
        end
        if bg ~= run_bg then
            if run_bg ~= View.PAPER then
                buf:paintRect(x0 + (run_start - 1) * cw, y, (c - run_start) * cw, ch, grey(run_bg))
            end
            run_start, run_bg = c, bg
        end
    end

    -- characters
    local underline_y = min(y + ch - 1, y + self.baseline + max(1, floor(ch / 12)))
    local underline_h = max(1, floor(ch / 16))
    for c = 1, cols do
        local s = self:_style(attrs[c] or 0)
        local char = chars[c]
        local fg = (c == cursor_c) and s[2] or s[1]
        local x = x0 + (c - 1) * cw
        if char and char ~= " " and char ~= "" then
            local g = self:_glyph(char, s[3])
            if g then
                if g.box then
                    self:_drawBox(g.box, x, y, grey(fg))
                else
                    self:_drawGlyph(g, x, y, grey(fg))
                end
            end
        end
        if s[4] then
            buf:paintRect(x, underline_y, cw, min(underline_h, y + ch - underline_y), grey(fg))
        end
    end
end

-- When looking at earlier output, say so in the top right corner.
function InkTermScreen:_drawScrollNote()
    local n = self.view.offset
    if n <= 0 then return end
    local label = TextWidget:new{
        text = T(N_("%1 line back", "%1 lines back", n), n),
        face = Font:getFace("cfont", 16),
        fgcolor = Blitbuffer.COLOR_WHITE,
    }
    local size = label:getSize()
    local pad = Size.padding.default
    local w, h = size.w + 2 * pad, size.h + pad
    self.buf:paintRect(self.width - w, 0, w, h, Blitbuffer.COLOR_BLACK)
    label:paintTo(self.buf, self.width - w + pad, floor(pad / 2))
    label:free()
end

-- Bring the off-screen buffer up to date. Returns the changed area (buffer
-- coordinates, which are also our own) and how many rows changed; nil if none.
function InkTermScreen:_drawDirty()
    if self.styles_reverse ~= (self.vt.reverse_screen or false) then
        self.styles_reverse = self.vt.reverse_screen or false
        self.styles, self.style_count = {}, 0
        self.view:invalidate()
    end
    local dirty, count, first, last = self.view:takeDirty()
    if count == 0 then return nil end
    for r in pairs(dirty) do
        if r <= self.rows then self:_drawRow(r) end
    end
    if count >= self.rows then
        self:_drawScrollNote()
        return Geom:new{ x = 0, y = 0, w = self.width, h = self.grid_h }, count, first, last
    end
    return self:_rowsRegion(first, last), count, first, last
end

function InkTermScreen:_rowsRegion(first, last)
    local y = self.pad_y + (first - 1) * self.cell_h
    return Geom:new{ x = 0, y = y, w = self.width, h = (last - first + 1) * self.cell_h }
end

-- ---------------------------------------------------------------- the key row

local function rowLabel(id)
    if id == "esc" then return _("Esc")
    elseif id == "tab" then return _("Tab")
    elseif id == "ctrl" then return _("Ctrl")
    elseif id == "alt" then return _("Alt")
    elseif id == "left" then return "←"
    elseif id == "up" then return "↑"
    elseif id == "down" then return "↓"
    elseif id == "right" then return "→"
    elseif id == "keyboard" then return _("Keys")
    elseif id == "menu" then return _("Menu")
    end
    return id
end

function InkTermScreen:_freeLabels()
    for _k, widget in pairs(self.label_widgets or {}) do widget:free() end
    self.label_widgets = {}
    self.label_face = nil
end

-- One font size for all labels: the largest at which the widest label fits its key.
function InkTermScreen:_labelFace()
    if self.label_face then return self.label_face end
    local narrowest = math.huge
    for _k, slot in ipairs(self.row_slots) do narrowest = min(narrowest, slot.w) end
    local room = narrowest - 4 * Size.padding.small
    local face
    for size = 20, 10, -1 do
        face = Font:getFace("cfont", size)
        local widest = 0
        for _k, def in ipairs(Keys.ROW) do
            widest = max(widest, RenderText:sizeUtf8Text(0, Screen:getWidth(), face, rowLabel(def.id), true, true).x)
        end
        if widest <= room then break end
    end
    self.label_face = face
    return face
end

function InkTermScreen:_label(id, inverted)
    local key = id .. (inverted and "|i" or "")
    local widget = self.label_widgets[key]
    if not widget then
        widget = TextWidget:new{
            text = rowLabel(id),
            face = self:_labelFace(),
            bold = true,
            fgcolor = inverted and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
        }
        self.label_widgets[key] = widget
    end
    return widget
end

function InkTermScreen:_paintKeyRow(bb, x, y)
    local top = y + self.keyrow_y
    local bordered = G_reader_settings:nilOrTrue("keyboard_key_border")
    bb:paintRect(x, top, self.width, self.keyrow_h, bordered and Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_WHITE)
    bb:paintRect(x, top, self.width, Size.line.medium, Blitbuffer.COLOR_BLACK)
    local gap = Size.padding.small
    for i, slot in ipairs(self.row_slots) do
        local def = Keys.ROW[i]
        local active = def.sticky and self.keys[def.sticky]
        local kx = x + slot.x + gap
        local ky = top + (slot.row - 1) * self.key_h + gap + Size.line.medium
        local kw, kh = slot.w - 2 * gap, self.key_h - 2 * gap - Size.line.medium
        bb:paintRect(kx, ky, kw, kh, active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
        if not bordered and not active then
            bb:paintBorder(kx, ky, kw, kh, Size.border.thin, Blitbuffer.COLOR_BLACK)
        end
        local label = self:_label(def.id, active)
        local size = label:getSize()
        label:paintTo(bb, kx + floor((kw - size.w) / 2), ky + floor((kh - size.h) / 2))
    end
end

function InkTermScreen:_keyRowRegion()
    return Geom:new{ x = 0, y = self.keyrow_y, w = self.width, h = self.keyrow_h }
end

function InkTermScreen:_refreshKeyRow()
    local region = self:_keyRowRegion()
    if self:_topState() == "clear" then
        self:_paintKeyRow(Screen.bb, self.dimen.x, self.dimen.y)
        UIManager:setDirty(nil, "ui", region)
    else
        UIManager:setDirty(self, function() return "ui", region end)
    end
end

-- ---------------------------------------------------------------- painting and refreshing

function InkTermScreen:paintTo(bb, x, y)
    if self.width ~= Screen:getWidth() or self.height ~= Screen:getHeight() then
        self:_screenChanged()
    end
    self.dimen.x, self.dimen.y = x, y
    local region = self:_drawDirty()
    if region then
        -- Rows that changed since our last own refresh: whoever asked for this
        -- repaint may only refresh another part of the screen.
        UIManager:setDirty(nil, "ui", region)
    end
    bb:blitFrom(self.buf, x, y, 0, 0, self.width, self.grid_h)
    self:_paintKeyRow(bb, x, y)
    local below = self.keyrow_y + self.keyrow_h
    if below < self.height then
        bb:paintRect(x, y + below, self.width, self.height - below, Blitbuffer.COLOR_WHITE)
    end
end

-- Draw what changed and ask for the cheapest e-ink refresh that suits it.
function InkTermScreen:_flush()
    self.needs_flush = false
    local region, count, first, last = self:_drawDirty()
    if not region then return end
    local kind = self.refresher:kind(count, self.rows, first, last)
    if kind == "full" then
        region = Geom:new{ x = 0, y = 0, w = self.width, h = self.grid_h }
    end
    if self:_topState() == "clear" then
        -- Nothing overlaps the grid: copy the rows straight to the screen
        -- instead of repainting ourselves and the keyboard above us.
        Screen.bb:blitFrom(self.buf, self.dimen.x + region.x, self.dimen.y + region.y,
            region.x, region.y, region.w, region.h)
        UIManager:setDirty(nil, kind, region)
    else
        UIManager:setDirty(self, function() return kind, region end)
    end
end

-- ---------------------------------------------------------------- the shell's output

function InkTermScreen:_pollSoon()
    if self.closed then return end
    self.pacer:kick(now())
    UIManager:unschedule(self._poll_fn)
    UIManager:scheduleIn(0.02, self._poll_fn)
end

function InkTermScreen:_poll()
    if self.closed then return end
    local bytes = 0
    if self.pty then
        local data = self.pty:read()
        if data == nil then
            self:_shellEnded()
            return -- polling starts again with the next shell
        end
        bytes = #data
        if bytes > 0 then self.vt:write(data) end
    elseif not self.needs_flush then
        return
    end
    local t = now()
    local flush, delay = self.pacer:tick(bytes, t)
    if flush or self.needs_flush then self:_flush() end
    -- Typing is drawn with quick, rough refreshes; tidy those rows up in a pause.
    local first, last = self.refresher:settle(t - self.pacer.last_activity)
    if first then
        UIManager:setDirty(nil, "ui", self:_rowsRegion(first, math.min(last, self.rows)))
    end
    if self.pty then UIManager:scheduleIn(delay, self._poll_fn) end
end

function InkTermScreen:_shellEnded()
    if self.pty then
        self.pty:close()
        self.pty = nil
    end
    self.shell_ended = true
    self:_flush()
    self:_askRestart(_("The shell has ended."))
end

function InkTermScreen:_askRestart(text)
    if self.closed then return end
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = _("Start again"),
        cancel_text = _("Close"),
        dismissable = false,
        ok_callback = function() self:restartShell() end,
        cancel_callback = function() self:close() end,
    })
end

function InkTermScreen:restartShell()
    if self.closed then return end
    self:_startShell()
    self.view:invalidate()
    self.refresher:reset()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

-- ---------------------------------------------------------------- input: bytes to the shell

function InkTermScreen:send(bytes)
    if self.keys:takeChanged() then self:_refreshKeyRow() end
    if not bytes or bytes == "" or not self.pty then return end
    self.pty:write(bytes)
    if self.view:scrollToBottom() then self.needs_flush = true end
    self:_pollSoon()
end

function InkTermScreen:sendKey(name, mods)
    self:send(self.keys:named(name, mods))
end

-- The on-screen keyboard calls these (we are its `inputbox`).
function InkTermScreen:addChars(chars) self:send(self.keys:text(chars)) end
function InkTermScreen:delChar() self:sendKey("backspace") end
function InkTermScreen:delWord() self:send("\23") end           -- Ctrl+W
function InkTermScreen:delToStartOfLine() self:send("\21") end  -- Ctrl+U
function InkTermScreen:leftChar() self:sendKey("left") end
function InkTermScreen:rightChar() self:sendKey("right") end
function InkTermScreen:upLine() self:sendKey("up") end
function InkTermScreen:downLine() self:sendKey("down") end
function InkTermScreen:goToStartOfLine() self:sendKey("home") end
function InkTermScreen:goToEndOfLine() self:sendKey("end") end
function InkTermScreen:scrollUp() self:scrollHistory(self.rows - 1) end
function InkTermScreen:scrollDown() self:scrollHistory(-(self.rows - 1)) end
-- Used by some keyboard layouts' input methods; a terminal has nothing to say.
function InkTermScreen:getChar() return "" end
function InkTermScreen:unfocus() end
function InkTermScreen:clear() end

function InkTermScreen:paste()
    local text = Device.input.getClipboardText and Device.input.getClipboardText()
    if not text or text == "" then
        UIManager:show(InfoMessage:new{ text = _("There is nothing to paste. Copy some text first."), timeout = 3 })
        return
    end
    self:send(self.keys:paste(text))
end

-- ---------------------------------------------------------------- history

-- lines > 0: towards earlier output.
function InkTermScreen:scrollHistory(lines)
    if self.view:scrollBy(lines) then
        self.refresher:reset()
        self:_flush()
    end
end

-- A swipe or drag over the grid. Full-screen programs (an editor, a pager) have
-- no history of ours to show, so they get Page Up / Page Down instead.
function InkTermScreen:_scrollGesture(lines)
    if lines == 0 then return end
    if self.vt.lines ~= self.vt.main then
        self:sendKey(lines > 0 and "pgup" or "pgdn")
    else
        self:scrollHistory(lines)
    end
end

-- ---------------------------------------------------------------- keyboard

function InkTermScreen:showKeyboard()
    if self.keyboard_shown or self.closed then return end
    self.keyboard_shown = true
    UIManager:show(self.keyboard)
    self:_relayout()
end

function InkTermScreen:hideKeyboard()
    if not self.keyboard_shown then return end
    self.keyboard_shown = false
    UIManager:close(self.keyboard)
    self:_relayout()
end

function InkTermScreen:toggleKeyboard()
    if self.keyboard_shown then self:hideKeyboard() else self:showKeyboard() end
end

-- The keyboard closed itself (a key on a device with buttons).
function InkTermScreen:_keyboardClosed()
    if not self.keyboard_shown then return end
    self.keyboard_shown = false
    self:_relayout()
end

function InkTermScreen:_screenChanged()
    local shown = self.keyboard_shown
    if shown then UIManager:close(self.keyboard) end
    self.keyboard:free()
    self:_newKeyboard()
    if shown then UIManager:show(self.keyboard) end
    self:_measureFont()
    self:_relayout()
end

function InkTermScreen:onScreenResize()
    if self.width ~= Screen:getWidth() or self.height ~= Screen:getHeight() then
        self:_screenChanged()
    end
end
InkTermScreen.onSetDimensions = InkTermScreen.onScreenResize

function InkTermScreen:setFontSize(size)
    size = View.clampFontSize(size)
    if size == self.font_size then return false end
    self.font_size = size
    G_reader_settings:saveSetting("inkterm_font_size", size)
    self:_measureFont()
    self:_relayout()
    return true
end

-- ---------------------------------------------------------------- gestures

function InkTermScreen:_rowKeyAt(x, y)
    if y < self.keyrow_y or y >= self.keyrow_y + self.keyrow_h then return nil end
    local row = floor((y - self.keyrow_y) / self.key_h) + 1
    for i, slot in ipairs(self.row_slots) do
        if slot.row == row and x >= slot.x and x < slot.x + slot.w then return Keys.ROW[i] end
    end
end

function InkTermScreen:pressRowKey(def)
    if def.sticky then
        self.keys:toggle(def.sticky)
        self.keys:takeChanged()
        self:_refreshKeyRow()
    elseif def.key then
        self:sendKey(def.key)
    elseif def.action == "toggle_keyboard" then
        self:toggleKeyboard()
    elseif def.action == "menu" then
        self:showMenu()
    end
end

function InkTermScreen:onTap(_arg, ges)
    if not self:_acceptsInput() then return false end
    local x, y = ges.pos.x - self.dimen.x, ges.pos.y - self.dimen.y
    local def = self:_rowKeyAt(x, y)
    if def then
        self:pressRowKey(def)
    elseif y < self.keyrow_y then
        if self.view.offset > 0 then
            self:scrollHistory(-self.view.offset) -- back to the latest output
        elseif not self.keyboard_shown then
            self:showKeyboard()
        end
    end
    return true
end
InkTermScreen.onHold = InkTermScreen.onTap

function InkTermScreen:onSwipe(_arg, ges)
    if not self:_acceptsInput() then return false end
    if ges.pos.y - self.dimen.y >= self.keyrow_y then return true end
    local page = max(1, self.rows - 1)
    if ges.direction == "south" then
        self:_scrollGesture(page)   -- finger down: bring earlier output into view
    elseif ges.direction == "north" then
        self:_scrollGesture(-page)
    end
    return true
end

-- A slow drag scrolls by as many lines as the finger travelled.
function InkTermScreen:onPan(_arg, ges)
    if not self:_acceptsInput() then return false end
    if ges.start_pos and ges.start_pos.y - self.dimen.y < self.keyrow_y and ges.relative then
        self._pan_dy = ges.relative.y
    else
        self._pan_dy = nil
    end
    return true
end

function InkTermScreen:onPanRelease()
    if not self:_acceptsInput() then return false end
    local dy = self._pan_dy
    self._pan_dy = nil
    if dy then
        local lines = dy >= 0 and floor(dy / self.cell_h) or -floor(-dy / self.cell_h)
        self:_scrollGesture(lines)
    end
    return true
end

-- ---------------------------------------------------------------- physical keys

function InkTermScreen:onKeyPress(key)
    if not self:_acceptsInput() then return false end
    local has_keyboard = Device:hasKeyboard()
    local bytes, action = self.keys:fromKeyEvent(key, {
        text_input = Device:hasKeyboardTextInput(),
        back_is_esc = has_keyboard,
        del_is_backspace = Device:hasSymKey(),
        page_keys_scroll = not has_keyboard,
    })
    if bytes then
        self:send(bytes)
        return true
    end
    if action == "scroll_up" then
        self:_scrollGesture(max(1, self.rows - 1))
    elseif action == "scroll_down" then
        self:_scrollGesture(-max(1, self.rows - 1))
    elseif action == "menu" then
        self:showMenu()
    elseif action == "toggle_keyboard" then
        self:toggleKeyboard()
    elseif action == "close" then
        self:close()
    elseif action ~= "wait_text" then
        return false -- not ours (screenshot shortcut, power button...)
    end
    return true
end
InkTermScreen.onKeyRepeat = InkTermScreen.onKeyPress

-- Characters typed on a physical keyboard.
function InkTermScreen:onTextInput(text)
    if not self:_acceptsInput() then return false end
    local held = Device.input and Device.input.modifiers
    if held and (held.Ctrl or held.Alt) then
        return true -- already sent by onKeyPress as Ctrl/Alt + key
    end
    self:send(self.keys:text(text))
    return true
end

-- ---------------------------------------------------------------- menu

function InkTermScreen:showMenu()
    if self.closed then return end
    local dialog
    local height = self:_touchSize()
    local function button(text, callback)
        return {
            text = text,
            height = height,
            callback = function()
                UIManager:close(dialog)
                callback()
            end,
        }
    end
    local function key(text, name)
        return button(text, function() self:sendKey(name) end)
    end
    local function control(text, ch)
        return button(text, function() self:send(self.keys:control(ch)) end)
    end
    local f_keys_1, f_keys_2 = {}, {}
    for i = 1, 6 do f_keys_1[i] = key("F" .. i, "f" .. i) end
    for i = 7, 12 do f_keys_2[i - 6] = key("F" .. i, "f" .. i) end

    dialog = ButtonDialog:new{
        title = _("Terminal"),
        title_align = "center",
        -- above the on-screen keyboard, which is a modal window
        modal = true,
        buttons = {
            { key(_("Page up"), "pgup"), key(_("Page down"), "pgdn"), key(_("Home"), "home"), key(_("End"), "end") },
            f_keys_1,
            f_keys_2,
            { control(_("Stop (Ctrl+C)"), "c"), control(_("End input (Ctrl+D)"), "d") },
            { control(_("Pause (Ctrl+Z)"), "z"), control(_("Clear screen (Ctrl+L)"), "l") },
            { button(_("Paste"), function() self:paste() end) },
            {
                button(_("Smaller text"), function() self:setFontSize(self.font_size - 1) end),
                button(_("Larger text"), function() self:setFontSize(self.font_size + 1) end),
            },
            {
                button(_("Restart shell"), function() self:restartShell() end),
                button(_("Close"), function() self:close() end),
            },
        },
    }
    self.menu = dialog
    UIManager:show(dialog)
end

-- ---------------------------------------------------------------- opening and closing

function InkTermScreen:onShow()
    if self.keyboard_shown then UIManager:show(self.keyboard) end
    return true
end

function InkTermScreen:close()
    if self.closed then return end
    UIManager:close(self, "full")
end

function InkTermScreen:onClose()
    self:close()
    return true
end

function InkTermScreen:onCloseWidget()
    if self.closed then return end
    self.closed = true
    UIManager:unschedule(self._poll_fn)
    if self.menu then UIManager:close(self.menu) end
    if self.keyboard then
        if self.keyboard_shown then UIManager:close(self.keyboard) end
        self.keyboard_shown = false
        self.keyboard:free()
    end
    if self.pty then
        self.pty:close()
        self.pty = nil
    end
    self:_freeLabels()
    if self.buf then
        self.buf:free()
        self.buf = nil
    end
    if self.on_close then self.on_close() end
end

return InkTermScreen
