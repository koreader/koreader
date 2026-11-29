-- Unit tests for InkTerm's VT engine features that pyte doesn't model.
-- Usage: luajit test_vt.lua <plugin_dir>
package.path = arg[1] .. "/?.lua;" .. package.path
local VT = require("vt")
local ok_n, fail_n = 0, 0
local function check(d, c) if c then ok_n = ok_n + 1; print("  ok   " .. d) else fail_n = fail_n + 1; print("  FAIL " .. d) end end
local E = "\27"

print("Alternate screen")
local vt = VT.new(4, 10)
vt:write("main1\r\nmain2")
vt:write(E .. "[?1049h")
check("alt screen starts blank", vt:screenText() == "\n\n\n")
vt:write(E .. "[1;1Hfull screen app")
vt:write(E .. "[?1049l")
check("main screen restored", vt:screenText() == "main1\nmain2\n\n")
check("cursor restored", vt.cur_r == 2 and vt.cur_c == 6)
vt:write(E .. "[?47hX" .. E .. "[?47l")
check("mode 47 also switches", vt:screenText() == "main1\nmain2\n\n")

print("Scrollback")
vt = VT.new(3, 10, { scrollback = 5 })
for i = 1, 10 do vt:write("line" .. i .. "\r\n") end
check("keeps the newest lines", #vt.scrollback == 5 and vt:lineText(nil, vt.scrollback[5]) == "line8")
vt:write(E .. "[?1049h")
for i = 1, 5 do vt:write("alt\r\n") end
check("alt screen doesn't pollute scrollback", vt:lineText(nil, vt.scrollback[5]) == "line8")
vt:write(E .. "[?1049l" .. E .. "[3J")
check("ED 3 clears scrollback", #vt.scrollback == 0)

print("Resize")
vt = VT.new(5, 10)
vt:write("a\r\nb\r\nc\r\nd\r\ne")
vt:resize(3, 6)
check("keeps the rows around the cursor", vt:screenText() == "c\nd\ne" and vt.cur_r == 3)
vt:resize(6, 20)
check("grows with blank rows", vt.rows == 6 and vt.cols == 20 and vt:lineText(1) == "c")
vt:write(E .. "[6;20HZ")
check("full new size usable", vt:lineText(6):sub(20, 20) == "Z")

print("Dirty tracking")
vt = VT.new(4, 10)
vt:takeDirty()
vt:write(E .. "[3;1Hx")
local d, all = vt:takeDirty()
check("only the changed row", d[3] and not d[1] and not d[2] and not all)
vt:write(E .. "[?1049h")
d, all = vt:takeDirty()
check("screen switch repaints everything", all)

print("Keys")
vt = VT.new(2, 10)
check("arrows normal mode", vt:keyBytes("up") == E .. "[A")
vt:write(E .. "[?1h")
check("arrows application mode (vim, less)", vt:keyBytes("up") == E .. "OA")
check("F5", vt:keyBytes("f5") == E .. "[15~")
check("Ctrl+C", VT.ctrlByte("c") == "\3")
check("Ctrl+[ is ESC", VT.ctrlByte("[") == E)
check("Ctrl+space is NUL", VT.ctrlByte(" ") == "\0")
vt:write(E .. "[?2004h")
check("bracketed paste", vt:pasteBytes("hi") == E .. "[200~hi" .. E .. "[201~")

print("Attributes")
vt = VT.new(1, 10)
vt:write(E .. "[1;7;31;44mX")
local _, a = vt:cell(1, 1)
check("bold + reverse kept", bit.band(a, VT.BOLD) ~= 0 and bit.band(a, VT.REVERSE) ~= 0)
check("fg/bg colours kept", VT.fg(a) == 1 and VT.bg(a) == 4)
vt:write(E .. "[0m" .. E .. "[44m" .. E .. "[K")
_, a = vt:cell(1, 5)
check("erase uses the current background (BCE)", VT.bg(a) == 4)
vt:write(E .. "[38;2;255;255;255mW")
_, a = vt:cell(1, 2)
check("true colour mapped to a grey", VT.fg(a) >= 232 and VT.fg(a) <= 255)

print("Robustness")
vt = VT.new(3, 5)
local junk = {}
math.randomseed(42)
for i = 1, 20000 do junk[i] = string.char(math.random(0, 255)) end
local ok = pcall(function() vt:write(table.concat(junk)) end)
check("random bytes don't crash", ok)
check("cursor stays on screen", vt.cur_r >= 1 and vt.cur_r <= 3 and vt.cur_c >= 1 and vt.cur_c <= 5)
local big = string.rep("0123456789", 20000)
local t0 = os.clock()
vt = VT.new(40, 80)
vt:write(big)
local secs = os.clock() - t0
check(string.format("200 KB of output in %.2fs on this PC", secs), secs < 2)

print(("passed: %d  failed: %d"):format(ok_n, fail_n))
os.exit(fail_n == 0 and 0 or 1)
