--[[
InkTerm VT engine: a VT100/xterm-subset terminal emulator in plain Lua.

No KOReader dependencies, so it can be tested anywhere LuaJIT runs.

  local VT = require("vt")
  local vt = VT.new(rows, cols, { reply = function(s) pty:write(s) end })
  vt:write(bytes_from_pty)
  vt:cell(r, c)        --> char (UTF-8 string), attr (number)
  vt:lineText(r)       --> the row as a string
  vt:takeDirty()       --> { [row] = true, ... } rows changed since last call
  vt.cur_r, vt.cur_c   --> cursor (1-based); vt.cursor_visible

Supported: C0 controls, cursor movement, erase, insert/delete chars and lines,
scroll regions, scroll up/down, SGR (bold, underline, reverse, italic, 16/256/
true colour kept for grey rendering), deferred autowrap, tab stops, origin mode,
insert mode, alternate screen (47/1047/1049), save/restore cursor, DEC special
graphics (line drawing), cursor-key application mode, bracketed paste flag,
device attribute / status / cursor position replies, scrollback.
--]]

local bit = require("bit")
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

local VT = {}
VT.__index = VT

-- Attribute bits (low 8 bits); fg in bits 8..16, bg in bits 17..25 (value+1, 0 = default)
VT.BOLD, VT.UNDERLINE, VT.REVERSE, VT.ITALIC, VT.DIM, VT.HIDDEN = 1, 2, 4, 8, 16, 32
local FLAGS_MASK = 0xFF

function VT.fg(attr) local v = band(rshift(attr, 8), 0x1FF); return v > 0 and v - 1 or nil end
function VT.bg(attr) local v = band(rshift(attr, 17), 0x1FF); return v > 0 and v - 1 or nil end
local function with_fg(attr, c) return bor(band(attr, bit.bnot(lshift(0x1FF, 8))), lshift(c and (c + 1) or 0, 8)) end
local function with_bg(attr, c) return bor(band(attr, bit.bnot(lshift(0x1FF, 17))), lshift(c and (c + 1) or 0, 17)) end

-- DEC special graphics (ESC ( 0): line drawing
local DEC_GRAPHICS = {
    ["`"] = "◆", a = "▒", b = "␉", c = "␌", d = "␍", e = "␊", f = "°", g = "±", h = "␤", i = "␋",
    j = "┘", k = "┐", l = "┌", m = "└", n = "┼", o = "⎺", p = "⎻", q = "─", r = "⎼", s = "⎽",
    t = "├", u = "┤", v = "┴", w = "┬", x = "│", y = "≤", z = "≥", ["{"] = "π", ["|"] = "≠",
    ["}"] = "£", ["~"] = "·",
}

local function blank_line(cols, attr)
    local chars, attrs = {}, {}
    for c = 1, cols do chars[c] = " "; attrs[c] = attr or 0 end
    return { chars = chars, attrs = attrs }
end

function VT.new(rows, cols, opts)
    opts = opts or {}
    local self = setmetatable({}, VT)
    self.reply = opts.reply or function() end
    self.bell = opts.bell or function() end
    self.max_scrollback = opts.scrollback or 1000
    self.scrollback = {}
    self:_reset(rows, cols)
    return self
end

function VT:_reset(rows, cols)
    self.rows, self.cols = rows or self.rows, cols or self.cols
    self.main = {}
    for r = 1, self.rows do self.main[r] = blank_line(self.cols) end
    self.lines = self.main
    self.alt = nil
    self.cur_r, self.cur_c = 1, 1
    self.wrap_pending = false
    self.attr = 0
    self.top, self.bottom = 1, self.rows
    self.autowrap, self.origin, self.insert, self.lnm = true, false, false, false
    self.cursor_keys_app, self.keypad_app, self.bracketed_paste = false, false, false
    self.cursor_visible = true
    self.reverse_screen = false
    self.g = { "B", "B" }  -- G0, G1 charsets ("0" = DEC graphics)
    self.gl = 1
    self.saved = nil
    self.tabs = {}
    for c = 9, self.cols, 8 do self.tabs[c] = true end
    self.state = "ground"
    self.utf8_buf, self.utf8_need = "", 0
    self.params, self.intermediate, self.private, self.osc = "", "", "", ""
    self.dirty = {}
    self:_dirtyAll()
end

function VT:_dirtyAll()
    for r = 1, self.rows do self.dirty[r] = true end
    self.all_dirty = true
end

function VT:takeDirty()
    local d, all = self.dirty, self.all_dirty
    self.dirty, self.all_dirty = {}, false
    return d, all
end

-- ---------------------------------------------------------------- accessors

function VT:cell(r, c)
    local line = self.lines[r]
    return line.chars[c], line.attrs[c]
end

function VT:lineText(r, line)
    line = line or self.lines[r]
    return (table.concat(line.chars):gsub("%s+$", ""))
end

function VT:screenText()
    local out = {}
    for r = 1, self.rows do out[r] = self:lineText(r) end
    return table.concat(out, "\n")
end

-- ---------------------------------------------------------------- primitives

local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end

-- Erase colour: blank cells keep the current background (xterm's BCE)
function VT:_blankAttr()
    return with_bg(0, VT.bg(self.attr))
end

function VT:_scrollUp(n, top, bottom)
    top, bottom = top or self.top, bottom or self.bottom
    n = clamp(n, 0, bottom - top + 1)
    for _ = 1, n do
        local gone = table.remove(self.lines, top)
        if top == 1 and self.lines == self.main then
            table.insert(self.scrollback, gone)
            if #self.scrollback > self.max_scrollback then table.remove(self.scrollback, 1) end
        end
        table.insert(self.lines, bottom, blank_line(self.cols, self:_blankAttr()))
    end
    for r = top, bottom do self.dirty[r] = true end
end

function VT:_scrollDown(n, top, bottom)
    top, bottom = top or self.top, bottom or self.bottom
    n = clamp(n, 0, bottom - top + 1)
    for _ = 1, n do
        table.remove(self.lines, bottom)
        table.insert(self.lines, top, blank_line(self.cols, self:_blankAttr()))
    end
    for r = top, bottom do self.dirty[r] = true end
end

function VT:_eraseCells(r, c1, c2)
    local line = self.lines[r]
    local a = self:_blankAttr()
    for c = math.max(1, c1), math.min(self.cols, c2) do line.chars[c] = " "; line.attrs[c] = a end
    self.dirty[r] = true
end

function VT:_moveTo(r, c)
    local top, bottom = 1, self.rows
    if self.origin then top, bottom = self.top, self.bottom; r = r + self.top - 1 end
    self.cur_r = clamp(r, top, bottom)
    self.cur_c = clamp(c, 1, self.cols)
    self.wrap_pending = false
end

function VT:_lineFeed()
    if self.cur_r == self.bottom then
        self:_scrollUp(1)
    elseif self.cur_r < self.rows then
        self.cur_r = self.cur_r + 1
    end
    self.wrap_pending = false
end

function VT:_reverseIndex()
    if self.cur_r == self.top then
        self:_scrollDown(1)
    elseif self.cur_r > 1 then
        self.cur_r = self.cur_r - 1
    end
    self.wrap_pending = false
end

function VT:_putChar(ch)
    if self.g[self.gl] == "0" and DEC_GRAPHICS[ch] then ch = DEC_GRAPHICS[ch] end
    if self.wrap_pending then
        if self.autowrap then
            self.cur_c = 1
            self:_lineFeed()
        end
        self.wrap_pending = false
    end
    local line = self.lines[self.cur_r]
    if self.insert then
        table.insert(line.chars, self.cur_c, ch); table.remove(line.chars)
        table.insert(line.attrs, self.cur_c, self.attr); table.remove(line.attrs)
    else
        line.chars[self.cur_c] = ch
        line.attrs[self.cur_c] = self.attr
    end
    self.dirty[self.cur_r] = true
    self.last_char = ch
    if self.cur_c == self.cols then
        self.wrap_pending = true
    else
        self.cur_c = self.cur_c + 1
    end
end

-- ---------------------------------------------------------------- saving cursor / alt screen

function VT:_saveCursor()
    self.saved = { r = self.cur_r, c = self.cur_c, attr = self.attr, origin = self.origin,
                   autowrap = self.autowrap, g = { self.g[1], self.g[2] }, gl = self.gl,
                   wrap_pending = self.wrap_pending }
end

function VT:_restoreCursor()
    local s = self.saved
    if not s then self:_moveTo(1, 1); self.attr = 0; return end
    self.cur_r, self.cur_c = clamp(s.r, 1, self.rows), clamp(s.c, 1, self.cols)
    self.attr, self.origin, self.autowrap = s.attr, s.origin, s.autowrap
    self.g = { s.g[1], s.g[2] }; self.gl = s.gl
    self.wrap_pending = s.wrap_pending
end

function VT:_setAltScreen(on, clear)
    if on and self.lines == self.main then
        self.alt = {}
        for r = 1, self.rows do self.alt[r] = blank_line(self.cols) end
        self.lines = self.alt
        self:_dirtyAll()
    elseif not on and self.lines ~= self.main then
        self.lines = self.main
        self.alt = nil
        self:_dirtyAll()
    elseif on and clear then
        for r = 1, self.rows do self.lines[r] = blank_line(self.cols) end
        self:_dirtyAll()
    end
end

-- ---------------------------------------------------------------- resize

function VT:resize(rows, cols)
    if rows == self.rows and cols == self.cols then return end
    local function fit(lines)
        local out = {}
        -- keep the bottom part of the screen if it gets shorter (where the cursor usually is)
        local shift = math.max(0, math.min(#lines - rows, self.cur_r - rows))
        for r = 1, rows do
            local src = lines[r + shift]
            local line = blank_line(cols)
            if src then
                for c = 1, math.min(cols, #src.chars) do line.chars[c] = src.chars[c]; line.attrs[c] = src.attrs[c] end
            end
            out[r] = line
        end
        return out, shift
    end
    local shift
    local on_alt = self.lines ~= self.main
    self.main, shift = fit(self.main)
    if self.alt then self.alt = fit(self.alt) end
    self.lines = on_alt and self.alt or self.main
    self.rows, self.cols = rows, cols
    self.cur_r = clamp(self.cur_r - shift, 1, rows)
    self.cur_c = clamp(self.cur_c, 1, cols)
    self.wrap_pending = false
    self.top, self.bottom = 1, rows
    self.tabs = {}
    for c = 9, cols, 8 do self.tabs[c] = true end
    self:_dirtyAll()
end

-- ---------------------------------------------------------------- CSI handling

local function parse_params(s)
    local out = {}
    if s == "" then return out end
    for field in (s .. ";"):gmatch("([^;]*);") do
        -- sub-parameters (38:2:r:g:b) are flattened into the list
        local first = true
        for sub in (field .. ":"):gmatch("([^:]*):") do
            if first or sub ~= "" then out[#out + 1] = tonumber(sub) end
            first = false
        end
    end
    return out
end

local function p1(p, i, default)
    local v = p[i or 1]
    if v == nil or v == 0 then return default or 1 end
    return v
end

function VT:_sgr(p)
    if #p == 0 then p = { 0 } end
    local i = 1
    while i <= #p do
        local v = p[i] or 0
        if v == 0 then self.attr = 0
        elseif v == 1 then self.attr = bor(self.attr, VT.BOLD)
        elseif v == 2 then self.attr = bor(self.attr, VT.DIM)
        elseif v == 3 then self.attr = bor(self.attr, VT.ITALIC)
        elseif v == 4 then self.attr = bor(self.attr, VT.UNDERLINE)
        elseif v == 7 then self.attr = bor(self.attr, VT.REVERSE)
        elseif v == 8 then self.attr = bor(self.attr, VT.HIDDEN)
        elseif v == 21 or v == 22 then self.attr = band(self.attr, bit.bnot(VT.BOLD + VT.DIM))
        elseif v == 23 then self.attr = band(self.attr, bit.bnot(VT.ITALIC))
        elseif v == 24 then self.attr = band(self.attr, bit.bnot(VT.UNDERLINE))
        elseif v == 27 then self.attr = band(self.attr, bit.bnot(VT.REVERSE))
        elseif v == 28 then self.attr = band(self.attr, bit.bnot(VT.HIDDEN))
        elseif v >= 30 and v <= 37 then self.attr = with_fg(self.attr, v - 30)
        elseif v == 39 then self.attr = with_fg(self.attr, nil)
        elseif v >= 40 and v <= 47 then self.attr = with_bg(self.attr, v - 40)
        elseif v == 49 then self.attr = with_bg(self.attr, nil)
        elseif v >= 90 and v <= 97 then self.attr = with_fg(self.attr, v - 90 + 8)
        elseif v >= 100 and v <= 107 then self.attr = with_bg(self.attr, v - 100 + 8)
        elseif v == 38 or v == 48 then
            local color
            if p[i + 1] == 5 then
                color = clamp(p[i + 2] or 0, 0, 255); i = i + 2
            elseif p[i + 1] == 2 then
                -- true colour: keep the nearest grey on the 232..255 ramp (e-ink is grey anyway)
                local r, g, b = p[i + 2] or 0, p[i + 3] or 0, p[i + 4] or 0
                local y = (r * 299 + g * 587 + b * 114) / 1000
                color = 232 + clamp(math.floor(y / 256 * 24), 0, 23); i = i + 4
            end
            if v == 38 then self.attr = with_fg(self.attr, color) else self.attr = with_bg(self.attr, color) end
        end
        i = i + 1
    end
end

function VT:_setMode(private, p, on)
    for _, m in ipairs(p) do
        if private == "?" then
            if m == 1 then self.cursor_keys_app = on
            elseif m == 5 then self.reverse_screen = on; self:_dirtyAll()
            elseif m == 6 then self.origin = on; self:_moveTo(1, 1)
            elseif m == 7 then self.autowrap = on
            elseif m == 25 then self.cursor_visible = on
            elseif m == 47 or m == 1047 then self:_setAltScreen(on, m == 1047 and not on)
            elseif m == 1048 then if on then self:_saveCursor() else self:_restoreCursor() end
            elseif m == 1049 then
                if on then self:_saveCursor(); self:_setAltScreen(true, true)
                else self:_setAltScreen(false); self:_restoreCursor() end
            elseif m == 2004 then self.bracketed_paste = on
            end
        else
            if m == 4 then self.insert = on
            elseif m == 20 then self.lnm = on end
        end
    end
end

function VT:_csi(final)
    local p = parse_params(self.params)
    local private, inter = self.private, self.intermediate
    local r, c = self.cur_r, self.cur_c
    if inter ~= "" and final ~= "q" and final ~= "p" then return end -- ignore DECSCUSR etc.

    if final == "A" then self:_moveTo(math.max(r - p1(p), (r >= self.top) and self.top or 1) - (self.origin and self.top - 1 or 0), c)
    elseif final == "B" or final == "e" then
        self:_moveTo(math.min(r + p1(p), (r <= self.bottom) and self.bottom or self.rows) - (self.origin and self.top - 1 or 0), c)
    elseif final == "C" or final == "a" then self.cur_c = clamp(c + p1(p), 1, self.cols); self.wrap_pending = false
    elseif final == "D" then self.cur_c = clamp(c - p1(p), 1, self.cols); self.wrap_pending = false
    elseif final == "E" then self:_moveTo(math.min(r + p1(p), self.bottom) - (self.origin and self.top - 1 or 0), 1)
    elseif final == "F" then self:_moveTo(math.max(r - p1(p), self.top) - (self.origin and self.top - 1 or 0), 1)
    elseif final == "G" or final == "`" then self.cur_c = clamp(p1(p), 1, self.cols); self.wrap_pending = false
    elseif final == "H" or final == "f" then self:_moveTo(p1(p, 1), p1(p, 2))
    elseif final == "d" then self:_moveTo(p1(p), self.cur_c)
    elseif final == "I" then for _ = 1, p1(p) do self:_tab() end
    elseif final == "Z" then
        for _ = 1, p1(p) do
            local col = self.cur_c - 1
            while col > 1 and not self.tabs[col] do col = col - 1 end
            self.cur_c = math.max(1, col)
        end
        self.wrap_pending = false
    elseif final == "J" then
        local mode = p[1] or 0
        if mode == 0 then
            self:_eraseCells(r, c, self.cols)
            for rr = r + 1, self.rows do self:_eraseCells(rr, 1, self.cols) end
        elseif mode == 1 then
            for rr = 1, r - 1 do self:_eraseCells(rr, 1, self.cols) end
            self:_eraseCells(r, 1, c)
        elseif mode == 2 then
            for rr = 1, self.rows do self:_eraseCells(rr, 1, self.cols) end
        elseif mode == 3 then
            self.scrollback = {}
        end
    elseif final == "K" then
        local mode = p[1] or 0
        if mode == 0 then self:_eraseCells(r, c, self.cols)
        elseif mode == 1 then self:_eraseCells(r, 1, c)
        elseif mode == 2 then self:_eraseCells(r, 1, self.cols) end
    elseif final == "X" then self:_eraseCells(r, c, c + p1(p) - 1)
    elseif final == "@" then
        local line, n = self.lines[r], math.min(p1(p), self.cols - c + 1)
        for _ = 1, n do
            table.insert(line.chars, c, " "); table.remove(line.chars)
            table.insert(line.attrs, c, self:_blankAttr()); table.remove(line.attrs)
        end
        self.dirty[r] = true; self.wrap_pending = false
    elseif final == "P" then
        local line, n = self.lines[r], math.min(p1(p), self.cols - c + 1)
        for _ = 1, n do
            table.remove(line.chars, c); table.insert(line.chars, " ")
            table.remove(line.attrs, c); table.insert(line.attrs, self:_blankAttr())
        end
        self.dirty[r] = true; self.wrap_pending = false
    elseif final == "L" then
        if r >= self.top and r <= self.bottom then self:_scrollDown(p1(p), r, self.bottom); self.cur_c = 1 end
        self.wrap_pending = false
    elseif final == "M" then
        if r >= self.top and r <= self.bottom then self:_scrollUp(p1(p), r, self.bottom); self.cur_c = 1 end
        self.wrap_pending = false
    elseif final == "S" and private == "" then self:_scrollUp(p1(p))
    elseif final == "T" and private == "" and #p <= 1 then self:_scrollDown(p1(p))
    elseif final == "b" then
        if self.last_char then for _ = 1, p1(p) do self:_putChar(self.last_char) end end
    elseif final == "g" then
        local mode = p[1] or 0
        if mode == 0 then self.tabs[c] = nil elseif mode == 3 then self.tabs = {} end
    elseif final == "h" then self:_setMode(private, p, true)
    elseif final == "l" then self:_setMode(private, p, false)
    elseif final == "m" and private == "" then self:_sgr(p)
    elseif final == "r" and private == "" then
        local top, bottom = p1(p, 1), p[2] and p[2] > 0 and p[2] or self.rows
        bottom = math.min(bottom, self.rows)
        if top < bottom then self.top, self.bottom = top, bottom; self:_moveTo(1, 1) end
    elseif final == "s" and private == "" then self:_saveCursor()
    elseif final == "u" and private == "" then self:_restoreCursor()
    elseif final == "c" then
        if private == ">" then self.reply("\27[>0;0;0c") elseif private == "" then self.reply("\27[?1;2c") end
    elseif final == "n" then
        if p[1] == 5 then self.reply("\27[0n")
        elseif p[1] == 6 then
            local rr = self.origin and (self.cur_r - self.top + 1) or self.cur_r
            self.reply(string.format("\27[%d;%dR", rr, self.cur_c))
        end
    elseif final == "p" and inter == "!" then self:_softReset()
    end
end

function VT:_softReset()
    self.cursor_visible, self.insert, self.origin, self.autowrap = true, false, false, true
    self.cursor_keys_app, self.keypad_app = false, false
    self.top, self.bottom = 1, self.rows
    self.attr = 0
    self.g, self.gl = { "B", "B" }, 1
    self.saved = nil
end

function VT:_tab()
    local c = self.cur_c + 1
    while c < self.cols and not self.tabs[c] do c = c + 1 end
    self.cur_c = math.min(c, self.cols)
end

-- ---------------------------------------------------------------- ESC handling

function VT:_esc(ch)
    if ch == "7" then self:_saveCursor()
    elseif ch == "8" then self:_restoreCursor()
    elseif ch == "D" then self:_lineFeed()
    elseif ch == "E" then self.cur_c = 1; self:_lineFeed()
    elseif ch == "M" then self:_reverseIndex()
    elseif ch == "H" then self.tabs[self.cur_c] = true
    elseif ch == "c" then
        local sb = self.scrollback
        self:_reset(self.rows, self.cols); self.scrollback = sb
    elseif ch == "=" then self.keypad_app = true
    elseif ch == ">" then self.keypad_app = false
    end
end

-- ---------------------------------------------------------------- main input

function VT:_control(b)
    if b == 7 then self.bell()
    elseif b == 8 then
        if self.cur_c > 1 then self.cur_c = self.cur_c - 1 end
        self.wrap_pending = false
    elseif b == 9 then self:_tab(); self.wrap_pending = false
    elseif b >= 10 and b <= 12 then
        self:_lineFeed()
        if self.lnm then self.cur_c = 1 end
    elseif b == 13 then self.cur_c = 1; self.wrap_pending = false
    elseif b == 14 then self.gl = 2
    elseif b == 15 then self.gl = 1
    end
end

function VT:write(data)
    local i, n = 1, #data
    local byte, sub = string.byte, string.sub
    while i <= n do
        local b = byte(data, i)
        local st = self.state
        if b == 24 or b == 26 then -- CAN, SUB abort any sequence
            self.state = "ground"
        elseif b == 27 and st ~= "osc" and st ~= "str" then
            self.state = "esc"; self.params, self.intermediate, self.private = "", "", ""
            self.utf8_need = 0
        elseif st == "ground" then
            if self.utf8_need > 0 then
                if b >= 0x80 and b < 0xC0 then
                    self.utf8_buf = self.utf8_buf .. string.char(b)
                    self.utf8_need = self.utf8_need - 1
                    if self.utf8_need == 0 then self:_putChar(self.utf8_buf) end
                else
                    self.utf8_need = 0
                    i = i - 1 -- reprocess this byte
                end
            elseif b < 32 then self:_control(b)
            elseif b < 127 then
                -- fast path: a run of printable ASCII
                local j = i
                while j < n do
                    local nb = byte(data, j + 1)
                    if nb < 32 or nb >= 127 then break end
                    j = j + 1
                end
                for k = i, j do self:_putChar(sub(data, k, k)) end
                i = j
            elseif b == 127 then -- DEL: ignored
            elseif b >= 0xC2 and b <= 0xDF then self.utf8_buf, self.utf8_need = string.char(b), 1
            elseif b >= 0xE0 and b <= 0xEF then self.utf8_buf, self.utf8_need = string.char(b), 2
            elseif b >= 0xF0 and b <= 0xF4 then self.utf8_buf, self.utf8_need = string.char(b), 3
            else self:_putChar("?") end
        elseif st == "esc" then
            local ch = sub(data, i, i)
            if ch == "[" then self.state = "csi"
            elseif ch == "]" then self.state = "osc"; self.osc = ""
            elseif ch == "P" or ch == "X" or ch == "^" or ch == "_" then self.state = "str"
            elseif ch == "(" or ch == ")" then self.state = "charset"; self.charset_slot = (ch == "(") and 1 or 2
            elseif ch == "#" then self.state = "hash"
            elseif ch == "%" or ch == " " then self.state = "skip1"
            else self.state = "ground"; self:_esc(ch) end
        elseif st == "csi" then
            if b >= 0x30 and b <= 0x3F then
                local ch = sub(data, i, i)
                if (ch == "?" or ch == ">" or ch == "<" or ch == "=") and self.params == "" then
                    self.private = ch
                else
                    self.params = self.params .. ch
                end
            elseif b >= 0x20 and b <= 0x2F then
                self.intermediate = self.intermediate .. sub(data, i, i)
            elseif b >= 0x40 and b <= 0x7E then
                self.state = "ground"
                self:_csi(sub(data, i, i))
            elseif b < 32 then
                self:_control(b) -- controls are executed inside CSI
            else
                self.state = "ground"
            end
        elseif st == "osc" or st == "str" then
            -- OSC / DCS / PM / APC: swallow until BEL or ST (ESC \)
            if b == 7 then self.state = "ground"
            elseif b == 27 then self.state = "st"
            elseif st == "osc" and #self.osc < 512 then self.osc = self.osc .. string.char(b) end
        elseif st == "st" then
            self.state = "ground"
        elseif st == "charset" then
            self.g[self.charset_slot] = sub(data, i, i)
            self.state = "ground"
        elseif st == "hash" then
            if sub(data, i, i) == "8" then -- DECALN: fill screen with E
                for r = 1, self.rows do for c = 1, self.cols do
                    self.lines[r].chars[c] = "E"; self.lines[r].attrs[c] = 0 end end
                self:_dirtyAll(); self:_moveTo(1, 1)
            end
            self.state = "ground"
        elseif st == "skip1" then
            self.state = "ground"
        end
        i = i + 1
    end
end

-- ---------------------------------------------------------------- keyboard

VT.KEYS = {
    up = { "\27[A", "\27OA" }, down = { "\27[B", "\27OB" },
    right = { "\27[C", "\27OC" }, left = { "\27[D", "\27OD" },
    home = { "\27[H", "\27OH" }, ["end"] = { "\27[F", "\27OF" },
    pgup = "\27[5~", pgdn = "\27[6~", insert = "\27[2~", delete = "\27[3~",
    esc = "\27", tab = "\t", backtab = "\27[Z", enter = "\r", backspace = "\127",
    f1 = "\27OP", f2 = "\27OQ", f3 = "\27OR", f4 = "\27OS",
    f5 = "\27[15~", f6 = "\27[17~", f7 = "\27[18~", f8 = "\27[19~",
    f9 = "\27[20~", f10 = "\27[21~", f11 = "\27[23~", f12 = "\27[24~",
}

-- Bytes to send for a named key, honouring cursor-key application mode.
function VT:keyBytes(name)
    local k = VT.KEYS[name]
    if type(k) == "table" then return self.cursor_keys_app and k[2] or k[1] end
    return k
end

-- Ctrl+<char> -> control byte (Ctrl+A = 1 ... Ctrl+Z = 26, Ctrl+[ = ESC, Ctrl+space = NUL)
function VT.ctrlByte(ch)
    local b = ch:upper():byte()
    if not b then return nil end
    if ch == " " or ch == "@" or ch == "2" then return "\0" end
    if b >= 64 and b <= 95 then return string.char(b - 64) end
    if ch == "?" or ch == "8" then return "\127" end
    if ch == "3" then return "\27" end
    if ch == "4" then return "\28" end
    if ch == "5" then return "\29" end
    if ch == "6" then return "\30" end
    if ch == "7" or ch == "/" then return "\31" end
    return nil
end

function VT:pasteBytes(text)
    if self.bracketed_paste then return "\27[200~" .. text .. "\27[201~" end
    return text
end

return VT
