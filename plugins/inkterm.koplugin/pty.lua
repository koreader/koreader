--[[
InkTerm PTY: start a shell on a pseudo-terminal with LuaJIT's FFI (glibc, Linux).

  local Pty = require("pty")
  local p = Pty.spawn({ "/bin/sh", "-l" }, { TERM = "xterm", HOME = "/mnt/us" }, rows, cols)
  p:write("ls\r")
  local data = p:read()      -- string, "" if nothing yet, nil once the shell is gone
  p:resize(rows, cols)
  p:close()
--]]

local ffi = require("ffi")
local C = ffi.C

-- KOReader already declares some of these; redeclaring would throw, so each
-- declaration is tried on its own and an existing one is kept.
for _, decl in ipairs({
    "int posix_openpt(int flags);",
    "int grantpt(int fd);",
    "int unlockpt(int fd);",
    "char *ptsname(int fd);",
    "int fork(void);",
    "int setsid(void);",
    "int open(const char *pathname, int flags, ...);",
    "int close(int fd);",
    "int dup2(int oldfd, int newfd);",
    "int ioctl(int fd, unsigned long request, ...);",
    "int fcntl(int fd, int cmd, ...);",
    "long read(int fd, void *buf, unsigned long count);",
    "long write(int fd, const void *buf, unsigned long count);",
    "int execve(const char *path, char *const argv[], char *const envp[]);",
    "void _exit(int status);",
    "int kill(int pid, int sig);",
    "int waitpid(int pid, int *status, int options);",
    "int chdir(const char *path);",
    "int sigprocmask(int how, const void *set, void *oldset);",
    "void *signal(int signum, void *handler);",
    "int usleep(unsigned int usec);",
}) do
    pcall(ffi.cdef, decl)
end

-- Linux values (identical on ARM and x86)
local O_RDWR, O_NOCTTY, O_NONBLOCK = 2, 256, 2048
local F_GETFL, F_SETFL = 3, 4
local TIOCSCTTY, TIOCSWINSZ = 0x540E, 0x5414
local WNOHANG = 1
local SIGHUP, SIGKILL = 1, 9
local SIG_SETMASK = 2
local EAGAIN, EINTR = 11, 4

local Pty = {}
Pty.__index = Pty

local function set_winsize(fd, rows, cols)
    local ws = ffi.new("unsigned short[4]", rows, cols, 0, 0)
    C.ioctl(fd, TIOCSWINSZ, ws)
end

local function cstrings(list)
    local arr = ffi.new("char *[?]", #list + 1)
    local keep = {}
    for i, s in ipairs(list) do
        keep[i] = ffi.new("char[?]", #s + 1, s)
        arr[i - 1] = keep[i]
    end
    arr[#list] = nil
    return arr, keep
end

-- argv: { "/bin/sh", "-l" }   env: { KEY = "value" }   cwd: optional directory
function Pty.spawn(argv, env, rows, cols, cwd)
    local master = C.posix_openpt(O_RDWR + O_NOCTTY)
    if master < 0 then return nil, "posix_openpt failed (errno " .. ffi.errno() .. ")" end
    if C.grantpt(master) ~= 0 or C.unlockpt(master) ~= 0 then
        C.close(master)
        return nil, "grantpt/unlockpt failed"
    end
    local name_ptr = C.ptsname(master)
    if name_ptr == nil then
        C.close(master)
        return nil, "ptsname failed"
    end
    local slave_name = ffi.string(name_ptr)
    set_winsize(master, rows, cols)

    -- Prepare everything the child needs before forking.
    local env_list = {}
    for k, v in pairs(env or {}) do env_list[#env_list + 1] = k .. "=" .. v end
    local c_argv, keep_a = cstrings(argv)
    local c_env, keep_e = cstrings(env_list)
    local c_slave = ffi.new("char[?]", #slave_name + 1, slave_name)
    local c_path = ffi.new("char[?]", #argv[1] + 1, argv[1])
    local c_cwd = cwd and ffi.new("char[?]", #cwd + 1, cwd)
    local empty_mask = ffi.new("uint8_t[128]")

    local pid = C.fork()
    if pid < 0 then
        C.close(master)
        return nil, "fork failed"
    end
    if pid == 0 then
        -- Child: new session, the pty slave as controlling terminal and stdio.
        C.sigprocmask(SIG_SETMASK, empty_mask, nil)
        for sig = 1, 31 do
            if sig ~= SIGKILL and sig ~= 19 then C.signal(sig, nil) end -- SIG_DFL
        end
        C.setsid()
        local slave = C.open(c_slave, O_RDWR)
        if slave < 0 then C._exit(126) end
        C.ioctl(slave, TIOCSCTTY, ffi.cast("int", 0))
        C.dup2(slave, 0)
        C.dup2(slave, 1)
        C.dup2(slave, 2)
        if slave > 2 then C.close(slave) end
        C.close(master)
        for fd = 3, 255 do C.close(fd) end
        if c_cwd then C.chdir(c_cwd) end
        C.execve(c_path, c_argv, c_env)
        C._exit(127)
    end

    -- Parent: non-blocking reads.
    local flags = C.fcntl(master, F_GETFL)
    C.fcntl(master, F_SETFL, ffi.cast("int", bit.bor(flags, O_NONBLOCK)))
    local self = setmetatable({ fd = master, pid = pid, slave_name = slave_name }, Pty)
    self._keep = { keep_a, keep_e, c_argv, c_env }
    self.buf = ffi.new("char[?]", 65536)
    return self
end

-- Returns available output ("" if none yet), or nil when the shell has gone.
function Pty:read()
    if not self.fd then return nil end
    local out = {}
    for _ = 1, 8 do
        local n = tonumber(C.read(self.fd, self.buf, 65536))
        if n > 0 then
            out[#out + 1] = ffi.string(self.buf, n)
            if n < 65536 then break end
        elseif n == 0 then
            if #out > 0 then break end
            return nil
        else
            local e = ffi.errno()
            if e == EAGAIN or e == EINTR then break end
            if #out > 0 then break end
            return nil -- EIO: the slave side was closed (shell exited)
        end
    end
    return table.concat(out)
end

function Pty:write(s)
    if not self.fd or not s or #s == 0 then return end
    local off = 0
    for _ = 1, 100 do
        local n = tonumber(C.write(self.fd, ffi.cast("const char *", s) + off, #s - off))
        if n > 0 then
            off = off + n
            if off >= #s then return end
        elseif ffi.errno() ~= EAGAIN and ffi.errno() ~= EINTR then
            return
        end
    end
end

function Pty:resize(rows, cols)
    if self.fd then set_winsize(self.fd, rows, cols) end
end

-- true while the shell is running
function Pty:alive()
    if not self.pid then return false end
    local status = ffi.new("int[1]")
    local r = C.waitpid(self.pid, status, WNOHANG)
    if r == self.pid then
        self.pid = nil
        return false
    end
    return true
end

function Pty:close()
    if self.pid then
        C.kill(-self.pid, SIGHUP) -- the whole session
        C.kill(self.pid, SIGHUP)
        local status = ffi.new("int[1]")
        for _ = 1, 20 do
            if C.waitpid(self.pid, status, WNOHANG) == self.pid then self.pid = nil; break end
            C.usleep(10000)
        end
        if self.pid then
            C.kill(self.pid, SIGKILL)
            C.waitpid(self.pid, status, 0)
            self.pid = nil
        end
    end
    if self.fd then
        C.close(self.fd)
        self.fd = nil
    end
end

return Pty
