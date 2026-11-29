--[[
InkTerm view logic: everything the screen needs to decide *what* to draw and
*when*, with no KOReader dependencies (so it is tested without a screen).

  local View = require("inkterm_view")
  View.gridSize(width, height, cell_w, cell_h)   --> rows, cols
  View.greys(attr, reverse_screen)               --> fg, bg (0 black .. 255 white), bold, underline
  View.luminance(colour_index)                   --> 0..255
  View.codepoint("é")                            --> 233
  View.clampFontSize(n)

  local view = View.new(vt)       -- a window on the screen + scrollback
  view:scrollBy(n)                -- n > 0: back in history; returns true if it moved
  view:scrollToBottom()
  view:line(r)                    -- the line shown on row r: { chars = {}, attrs = {} }
  view:cursor()                   -- row, col of the cursor, or nil when it isn't shown
  view:takeDirty()                -- { [row] = true }, count, first, last
  view:invalidate()               -- everything must be redrawn

  local refresher = View.Refresher.new()
  refresher:kind(dirty_rows, rows, first, last)   --> "fast" | "ui" | "full"
  refresher:settle(quiet_seconds)         --> first, last: rows to refresh properly after typing

  local pacer = View.Pacer.new()
  pacer:kick(now)                         -- the user typed something
  pacer:tick(bytes_read, now)             --> flush (boolean), seconds until next poll
--]]

local bit = require("bit")
local VT = require("vt")

local band = bit.band
local floor, min, max = math.floor, math.min, math.max

local View = {}
View.__index = View

-- ---------------------------------------------------------------- grid size

View.MIN_ROWS, View.MIN_COLS = 2, 10
View.MAX_ROWS, View.MAX_COLS = 200, 400
View.FONT_MIN, View.FONT_MAX, View.FONT_DEFAULT = 8, 32, 12

-- How many character cells fit in width x height pixels.
function View.gridSize(width, height, cell_w, cell_h)
    local cols = floor(width / max(1, cell_w))
    local rows = floor(height / max(1, cell_h))
    rows = max(View.MIN_ROWS, min(View.MAX_ROWS, rows))
    cols = max(View.MIN_COLS, min(View.MAX_COLS, cols))
    return rows, cols
end

function View.clampFontSize(size)
    size = floor(tonumber(size) or View.FONT_DEFAULT)
    return max(View.FONT_MIN, min(View.FONT_MAX, size))
end

-- ---------------------------------------------------------------- colours as greys

View.INK, View.PAPER = 0, 255
-- Text keeps at least this much distance from its background.
View.MIN_CONTRAST = 120
-- Coloured text is drawn darker than its true brightness (lighter on dark
-- backgrounds): thin grey letters are hard to read on e-ink.
View.TEXT_RANGE = 0.35

local BASE16 = {
    { 0, 0, 0 }, { 205, 0, 0 }, { 0, 205, 0 }, { 205, 205, 0 },
    { 0, 0, 238 }, { 205, 0, 205 }, { 0, 205, 205 }, { 229, 229, 229 },
    { 127, 127, 127 }, { 255, 0, 0 }, { 0, 255, 0 }, { 255, 255, 0 },
    { 92, 92, 255 }, { 255, 0, 255 }, { 0, 255, 255 }, { 255, 255, 255 },
}
local CUBE = { 0, 95, 135, 175, 215, 255 }
local lum_cache = {}

-- Brightness (0 black .. 255 white) of an xterm 256-colour palette entry.
function View.luminance(index)
    local cached = lum_cache[index]
    if cached then return cached end
    local r, g, b
    if index < 16 then
        local rgb = BASE16[index + 1]
        r, g, b = rgb[1], rgb[2], rgb[3]
    elseif index < 232 then
        local i = index - 16
        r, g, b = CUBE[floor(i / 36) + 1], CUBE[floor(i / 6) % 6 + 1], CUBE[i % 6 + 1]
    else
        local v = 8 + (min(index, 255) - 232) * 10
        r, g, b = v, v, v
    end
    local y = floor((r * 299 + g * 587 + b * 114) / 1000 + 0.5)
    lum_cache[index] = y
    return y
end

-- Greys for one cell: black text on white paper by default, the reverse for
-- inverse video, and always enough contrast to read. Text without a colour of
-- its own is black on a light background and white on a dark one.
function View.greys(attr, reverse_screen)
    local fgi, bgi = VT.fg(attr), VT.bg(attr)
    local fg_lum = fgi and View.luminance(fgi)
    local bg_lum = bgi and View.luminance(bgi)
    local reverse = band(attr, VT.REVERSE) ~= 0
    if reverse_screen then reverse = not reverse end
    if reverse then fg_lum, bg_lum = (bg_lum or View.PAPER), (fg_lum or View.INK) end
    local bg = bg_lum or View.PAPER
    local fg
    if bg >= 128 then
        fg = fg_lum and floor(fg_lum * View.TEXT_RANGE) or View.INK
        fg = max(0, min(fg, bg - View.MIN_CONTRAST))
    else
        fg = fg_lum and (255 - floor((255 - fg_lum) * View.TEXT_RANGE)) or View.PAPER
        fg = min(255, max(fg, bg + View.MIN_CONTRAST))
    end
    if band(attr, VT.DIM) ~= 0 then
        fg = floor(fg + (bg - fg) * 0.35)
    end
    if band(attr, VT.HIDDEN) ~= 0 then fg = bg end
    return fg, bg, band(attr, VT.BOLD) ~= 0, band(attr, VT.UNDERLINE) ~= 0
end

-- ---------------------------------------------------------------- characters

-- Unicode code point of the first UTF-8 character in s (0xFFFD if malformed).
function View.codepoint(s)
    local b1 = s:byte(1)
    if not b1 then return 32 end
    if b1 < 0x80 then return b1 end
    local n, cp
    if b1 >= 0xF0 and b1 <= 0xF4 then n, cp = 3, band(b1, 0x07)
    elseif b1 >= 0xE0 and b1 < 0xF0 then n, cp = 2, band(b1, 0x0F)
    elseif b1 >= 0xC2 and b1 < 0xE0 then n, cp = 1, band(b1, 0x1F)
    else return 0xFFFD end
    for i = 2, n + 1 do
        local b = s:byte(i)
        if not b or b < 0x80 or b > 0xBF then return 0xFFFD end
        cp = cp * 64 + (b - 0x80)
    end
    return cp
end

-- Light box-drawing characters as "which arms does it have": up, down, left, right.
-- The screen draws these itself so that table borders join up.
View.BOX = {
    [0x2500] = { false, false, true, true }, -- ─
    [0x2502] = { true, true, false, false }, -- │
    [0x250C] = { false, true, false, true }, -- ┌
    [0x2510] = { false, true, true, false }, -- ┐
    [0x2514] = { true, false, false, true }, -- └
    [0x2518] = { true, false, true, false }, -- ┘
    [0x251C] = { true, true, false, true },  -- ├
    [0x2524] = { true, true, true, false },  -- ┤
    [0x252C] = { false, true, true, true },  -- ┬
    [0x2534] = { true, false, true, true },  -- ┴
    [0x253C] = { true, true, true, true },   -- ┼
}

-- ---------------------------------------------------------------- the window on the terminal

function View.new(vt)
    local self = setmetatable({}, View)
    self:setVT(vt)
    return self
end

function View:setVT(vt)
    self.vt = vt
    self.offset = 0          -- lines scrolled back into history
    self.force_all = true
    self.last_cur_r, self.last_cur_c = nil, nil
end

function View:invalidate()
    self.force_all = true
end

-- Scrollback only exists for the normal screen (not for full-screen programs).
function View:maxOffset()
    local vt = self.vt
    if vt.lines ~= vt.main then return 0 end
    return #vt.scrollback
end

function View:canScroll()
    return self:maxOffset() > 0
end

function View:scrollBy(n)
    local offset = max(0, min(self:maxOffset(), self.offset + n))
    if offset == self.offset then return false end
    self.offset = offset
    self.force_all = true
    return true
end

function View:scrollToBottom()
    if self.offset == 0 then return false end
    self.offset = 0
    self.force_all = true
    return true
end

local EMPTY_LINE = { chars = {}, attrs = {} }

function View:line(r)
    local vt = self.vt
    if self.offset == 0 then return vt.lines[r] or EMPTY_LINE end
    local sb = vt.scrollback
    local i = #sb - self.offset + r
    if i < 1 then return EMPTY_LINE end
    if i <= #sb then return sb[i] end
    return vt.lines[i - #sb] or EMPTY_LINE
end

function View:cursor()
    local vt = self.vt
    if self.offset > 0 or not vt.cursor_visible then return nil end
    return vt.cur_r, vt.cur_c
end

-- Rows that changed since the last call: what the terminal touched, plus the
-- rows the cursor left and entered.
function View:takeDirty()
    local vt = self.vt
    local vt_dirty, vt_all = vt:takeDirty()
    if self.offset > self:maxOffset() then -- history was cleared under us
        self.offset = self:maxOffset()
        self.force_all = true
    end
    local dirty, all = {}, self.force_all or vt_all
    if not all and self.offset > 0 and next(vt_dirty) then
        all = true -- new output while looking at history: what is shown has shifted
    end
    self.force_all = false
    if all then
        for r = 1, vt.rows do dirty[r] = true end
    else
        for r in pairs(vt_dirty) do
            if r >= 1 and r <= vt.rows then dirty[r] = true end
        end
    end
    local cur_r, cur_c = self:cursor()
    if cur_r ~= self.last_cur_r or cur_c ~= self.last_cur_c then
        if self.last_cur_r and self.last_cur_r <= vt.rows then dirty[self.last_cur_r] = true end
        if cur_r then dirty[cur_r] = true end
        self.last_cur_r, self.last_cur_c = cur_r, cur_c
    end
    local count, first, last = 0, nil, nil
    for r in pairs(dirty) do
        count = count + 1
        if not first or r < first then first = r end
        if not last or r > last then last = r end
    end
    return dirty, count, first, last
end

-- ---------------------------------------------------------------- which e-ink refresh

local Refresher = {}
Refresher.__index = Refresher
View.Refresher = Refresher

-- small_rows:   changes up to this many rows count as an echo ("fast").
-- full_every:   after this many partial refreshes the next large one is a "full"
--               (flashing) refresh that clears e-ink ghosting.
-- settle_after: seconds of quiet after which rows that only got "fast"
--               refreshes (black and white, rough edges) are refreshed properly.
function Refresher.new(opts)
    opts = opts or {}
    return setmetatable({
        small_rows = opts.small_rows or 2,
        full_every = opts.full_every or 30,
        settle_after = opts.settle_after or 0.8,
        count = 0,
        rough_first = nil, rough_last = nil,
    }, Refresher)
end

-- first, last (optional): the range of rows that changed.
function Refresher:kind(dirty_rows, rows, first, last)
    local small = dirty_rows <= self.small_rows and dirty_rows < rows
    self.count = self.count + 1
    local kind = small and "fast" or "ui"
    if not small and self.count >= self.full_every then
        self.count = 0
        kind = "full"
    end
    if first and last then
        if kind == "fast" then
            self.rough_first = math.min(self.rough_first or first, first)
            self.rough_last = math.max(self.rough_last or last, last)
        elseif self.rough_first and (kind == "full" or (first <= self.rough_first and last >= self.rough_last)) then
            self.rough_first, self.rough_last = nil, nil
        end
    end
    return kind
end

-- Rows to refresh again, properly, now that typing has paused; nil if none.
function Refresher:settle(quiet_seconds)
    if not self.rough_first or quiet_seconds < self.settle_after then return nil end
    local first, last = self.rough_first, self.rough_last
    self.rough_first, self.rough_last = nil, nil
    return first, last
end

-- A full refresh happened for another reason (keyboard shown, menu closed...).
function Refresher:reset()
    self.count = 0
    self.rough_first, self.rough_last = nil, nil
end

-- ---------------------------------------------------------------- when to poll and when to draw

local Pacer = {}
Pacer.__index = Pacer
View.Pacer = Pacer

-- fast:      seconds between polls while output is flowing or the user is typing
-- slow:      seconds between polls when nothing has happened for a while
-- echo:      output up to this many bytes, arriving on its own, is drawn at once
-- max_wait:  longest time output may stay undrawn while more keeps coming
function Pacer.new(opts)
    opts = opts or {}
    return setmetatable({
        fast = opts.fast or 0.03,
        slow = opts.slow or 0.5,
        echo = opts.echo or 32,
        max_wait = opts.max_wait or 0.3,
        pending = false,
        pending_since = 0,
        last_activity = -math.huge,
    }, Pacer)
end

function Pacer:kick(now)
    self.last_activity = now
end

function Pacer:tick(bytes, now)
    local flush = false
    if bytes > 0 then
        self.last_activity = now
        if not self.pending then
            self.pending = true
            self.pending_since = now
            if bytes <= self.echo then flush = true end
        end
        if now - self.pending_since >= self.max_wait then flush = true end
    elseif self.pending then
        flush = true -- the burst is over
    end
    if flush then self.pending = false end
    -- back off smoothly: fast right after activity, slow once things are quiet
    local quiet = now - self.last_activity
    local delay = max(self.fast, min(self.slow, quiet / 4))
    return flush, delay
end

return View
