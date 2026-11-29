--[[
InkTerm keys: turns what the user typed into the bytes a shell expects.
No KOReader dependencies.

  local Keys = require("inkterm_keys")
  local keys = Keys.new(vt)
  keys:toggle("ctrl")              -- sticky Ctrl (also "alt"); applies to the next key
  keys:text("a")                   --> bytes for typed characters (Ctrl+a = "\1" if Ctrl is armed)
  keys:named("up")                 --> "\27[A" or "\27OA" (application cursor mode)
  keys:named("f5", { ctrl = true })
  keys:control("c")                --> "\3"
  keys:paste(text)
  keys:fromKeyEvent(key, opts)     --> bytes, action   (a KOReader key press)
  Keys.rowLayout(width, count, min_width)   --> { { row, x, w }, ... }, rows

After text()/named() the sticky modifiers are released; `keys.changed` is set
when that happened so the key row can be redrawn.
--]]

local VT = require("vt")

local Keys = {}
Keys.__index = Keys

-- The key row, left to right. `key` is a named key, `sticky` a modifier,
-- `action` something the screen does itself.
Keys.ROW = {
    { id = "esc", key = "esc" },
    { id = "tab", key = "tab" },
    { id = "ctrl", sticky = "ctrl" },
    { id = "alt", sticky = "alt" },
    { id = "left", key = "left" },
    { id = "up", key = "up" },
    { id = "down", key = "down" },
    { id = "right", key = "right" },
    { id = "keyboard", action = "toggle_keyboard" },
    { id = "menu", action = "menu" },
}

function Keys.new(vt)
    return setmetatable({ vt = vt, ctrl = false, alt = false, changed = false }, Keys)
end

function Keys:setVT(vt)
    self.vt = vt
end

function Keys:toggle(which)
    self[which] = not self[which]
    self.changed = true
    return self[which]
end

function Keys:_release()
    if self.ctrl or self.alt then
        self.ctrl, self.alt = false, false
        self.changed = true
    end
end

-- Has a sticky modifier been released since the last call?
function Keys:takeChanged()
    local changed = self.changed
    self.changed = false
    return changed
end

local function first_char(s)
    local b = s:byte(1)
    local n = 1
    if b and b >= 0xF0 then n = 4 elseif b and b >= 0xE0 then n = 3 elseif b and b >= 0xC0 then n = 2 end
    return s:sub(1, n), s:sub(n + 1)
end

-- Typed characters. mods: { ctrl = bool, alt = bool } from a physical keyboard;
-- sticky Ctrl/Alt are added and then released. They apply to the first character.
function Keys:text(s, mods)
    if not s or s == "" then return "" end
    local ctrl = self.ctrl or (mods and mods.ctrl) or false
    local alt = self.alt or (mods and mods.alt) or false
    self:_release()
    s = s:gsub("\r\n", "\r"):gsub("\n", "\r")
    if not ctrl and not alt then return s end
    local ch, rest = first_char(s)
    if ctrl then ch = VT.ctrlByte(ch) or ch end
    if alt then ch = "\27" .. ch end
    return ch .. rest
end

-- xterm modifier number: 1 + shift(1) + alt(2) + ctrl(4)
local function mod_number(shift, alt, ctrl)
    return 1 + (shift and 1 or 0) + (alt and 2 or 0) + (ctrl and 4 or 0)
end

local CURSOR_FINAL = { up = "A", down = "B", right = "C", left = "D", home = "H", ["end"] = "F",
                       f1 = "P", f2 = "Q", f3 = "R", f4 = "S" }
local TILDE_CODE = { insert = 2, delete = 3, pgup = 5, pgdn = 6, f5 = 15, f6 = 17, f7 = 18, f8 = 19,
                     f9 = 20, f10 = 21, f11 = 23, f12 = 24 }

-- A named key (see VT.KEYS): arrows, home/end, pgup/pgdn, f1..f12, esc, tab,
-- enter, backspace, insert, delete. Returns nil for an unknown name.
function Keys:named(name, mods)
    local base = self.vt:keyBytes(name)
    if not base then return nil end
    local ctrl = self.ctrl or (mods and mods.ctrl) or false
    local alt = self.alt or (mods and mods.alt) or false
    local shift = (mods and mods.shift) or false
    self:_release()
    if not (ctrl or alt or shift) then return base end
    local m = mod_number(shift, alt, ctrl)
    if CURSOR_FINAL[name] then
        return "\27[1;" .. m .. CURSOR_FINAL[name]
    elseif TILDE_CODE[name] then
        return "\27[" .. TILDE_CODE[name] .. ";" .. m .. "~"
    elseif name == "tab" then
        if shift then base = self.vt:keyBytes("backtab") end
    elseif name == "backspace" then
        if ctrl then base = "\8" end
    end
    if alt then return "\27" .. base end
    return base
end

-- Ctrl+<char> from the menu ("c" -> "\3"); never sticky.
function Keys:control(ch)
    return VT.ctrlByte(ch)
end

function Keys:paste(text)
    if not text or text == "" then return "" end
    text = text:gsub("\r\n", "\r"):gsub("\n", "\r")
    return self.vt:pasteBytes(text)
end

-- KOReader key names -> our named keys
local KEY_NAMES = {
    Up = "up", Down = "down", Left = "left", Right = "right",
    Press = "enter", Backspace = "backspace", Tab = "tab",
    Home = "home", KeyHome = "home", End = "end", Insert = "insert",
    F1 = "f1", F2 = "f2", F3 = "f3", F4 = "f4", F5 = "f5", F6 = "f6",
    F7 = "f7", F8 = "f8", F9 = "f9", F10 = "f10", F11 = "f11", F12 = "f12",
}
local PAGE_KEYS = { RPgBack = "pgup", LPgBack = "pgup", RPgFwd = "pgdn", LPgFwd = "pgdn" }

--[[
A key press from a physical keyboard or the device's buttons.
key:  { key = "A", modifiers = { Ctrl = bool, Alt = bool, Shift = bool } } (a KOReader Key)
opts: text_input      the device also sends typed characters as text (TextInput events)
      back_is_esc     "Back" is the keyboard's Esc key
      del_is_backspace  the keyboard's only delete key is "Del"
      page_keys_scroll  page-turn buttons scroll the history instead of sending PgUp/PgDn
Returns bytes to send (or nil), and an action for the screen (or nil):
"scroll_up", "scroll_down", "menu", "toggle_keyboard", "close", "wait_text".
--]]
function Keys:fromKeyEvent(key, opts)
    opts = opts or {}
    local name = key.key
    local km = key.modifiers or {}
    local mods = { ctrl = km.Ctrl or false, alt = km.Alt or false, shift = km.Shift or false }

    if name == "Back" then
        if opts.back_is_esc then return self:named("esc", mods) end
        return nil, "close"
    elseif name == "Del" then
        return self:named(opts.del_is_backspace and "backspace" or "delete", mods)
    elseif name == "Menu" or name == "ContextMenu" then
        return nil, "menu"
    elseif name == "SymPress" or name == "ScreenKBPress" then
        return nil, "toggle_keyboard"
    elseif PAGE_KEYS[name] then
        if opts.page_keys_scroll or mods.shift then
            return nil, PAGE_KEYS[name] == "pgup" and "scroll_up" or "scroll_down"
        end
        return self:named(PAGE_KEYS[name], mods)
    elseif KEY_NAMES[name] then
        return self:named(KEY_NAMES[name], mods)
    elseif type(name) == "string" and #name == 1 then
        if mods.ctrl or mods.alt then
            local ch = mods.shift and name or name:lower()
            return self:text(ch, mods)
        end
        if opts.text_input then return nil, "wait_text" end
        return self:text(mods.shift and name or name:lower())
    end
    return nil
end

--[[
Lay out `count` keys of at least `min_width` pixels in `width` pixels: one row
if they fit, more rows if not. Returns { { row = 1, x = 0, w = 123 }, ... } and
the number of rows.
--]]
function Keys.rowLayout(width, count, min_width)
    local per_row = math.max(1, math.min(count, math.floor(width / math.max(1, min_width))))
    local rows = math.ceil(count / per_row)
    per_row = math.ceil(count / rows) -- balance the rows
    local out = {}
    local i = 0
    for row = 1, rows do
        local n = math.min(per_row, count - i)
        for k = 1, n do
            local x1 = math.floor(width * (k - 1) / n)
            local x2 = math.floor(width * k / n)
            i = i + 1
            out[i] = { row = row, x = x1, w = x2 - x1 }
        end
    end
    return out, rows
end

return Keys
