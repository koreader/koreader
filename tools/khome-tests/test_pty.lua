-- Runs a real shell through InkTerm's PTY + VT engine (Linux/glibc).
-- Usage: luajit test_pty.lua <plugin_dir>
package.path = arg[1] .. "/?.lua;" .. package.path
local Pty, VT = require("pty"), require("vt")
local ffi = require("ffi")
pcall(ffi.cdef, "int usleep(unsigned int usec);")
local ok_n, fail_n = 0, 0
local function check(d, c) if c then ok_n = ok_n + 1; print("  ok   " .. d) else fail_n = fail_n + 1; print("  FAIL " .. d) end end
local function pump(p, vt, secs)
    local t = 0
    while t < secs do
        local d = p:read()
        if d == nil then return false end
        if #d > 0 then vt:write(d) end
        ffi.C.usleep(20000); t = t + 0.02
    end
    return true
end
local vt
local p = assert(Pty.spawn({ "/bin/sh" }, { TERM = "xterm", PATH = "/usr/bin:/bin", HOME = "/tmp", PS1 = "$ " }, 10, 40, "/tmp"))
vt = VT.new(10, 40, { reply = function(s) p:write(s) end })
pump(p, vt, 0.3)
p:write("echo hello-$((6*7))\r")
pump(p, vt, 0.5)
check("shell runs and echoes", vt:screenText():find("hello%-42") ~= nil)
p:write("stty size; pwd\r")
pump(p, vt, 0.5)
check("window size reaches the shell (10 40)", vt:screenText():find("10 40") ~= nil)
check("working directory set", vt:screenText():find("\n/tmp") ~= nil)
p:resize(20, 60); vt:resize(20, 60)
p:write("clear; stty size\r")
pump(p, vt, 0.5)
check("resize reaches the shell (20 60)", vt:screenText():find("20 60") ~= nil)
p:write("tty\r")
pump(p, vt, 0.5)
check("has a real tty: " .. (vt:screenText():match("/dev/pts/%d+") or "?"), vt:screenText():find("/dev/pts/") ~= nil)
p:write("sleep 30\r")
pump(p, vt, 0.3)
p:write(VT.ctrlByte("c"))
p:write("echo after-ctrl-c\r")
pump(p, vt, 0.5)
check("Ctrl+C interrupts the foreground job", vt:screenText():find("after%-ctrl%-c") ~= nil)
p:write("vi /tmp/inkterm_test.txt\r")
pump(p, vt, 0.8)
p:write("ihello from vi" .. "\27" .. ":wq\r")
pump(p, vt, 0.8)
local f = io.open("/tmp/inkterm_test.txt"); local content = f and f:read("*a") or ""; if f then f:close() end
os.remove("/tmp/inkterm_test.txt")
check("full-screen editor works (vi wrote the file)", content:find("hello from vi") ~= nil)
p:write("exit\r")
local alive = pump(p, vt, 1.0)
check("read() reports the shell exited", alive == false)
check("alive() false after exit", p:alive() == false)
p:close()
local p2 = assert(Pty.spawn({ "/bin/sh", "-c", "sleep 60" }, {}, 5, 20))
local pid = p2.pid
p2:close()
check("close() ends a running shell", os.execute("kill -0 " .. pid .. " 2>/dev/null") ~= 0)
print(("passed: %d  failed: %d"):format(ok_n, fail_n))
os.exit(fail_n == 0 and 0 or 1)
