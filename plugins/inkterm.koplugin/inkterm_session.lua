--[[
InkTerm session: decides which shell to start and with which environment, and
starts it on a PTY.

  local Session = require("inkterm_session")
  local plan = Session.plan({ is_kindle = true })   --> { argv, env, cwd }
  local pty, err = Session.start(rows, cols, { is_kindle = true })

plan() has no side effects: `opts.exists(path)` and `opts.getenv(name)` can be
replaced in tests.

Test overrides (environment): KHOME_INKTERM_SHELL, KHOME_INKTERM_HOME.
--]]

local Pty = require("pty")

local Session = {}

Session.KMC_BIN = "/var/local/kmc/bin"
Session.KINDLE_HOME = "/mnt/us"
Session.DEFAULT_PATH = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
Session.TERMINFO_DIRS = { "/usr/share/terminfo", "/etc/terminfo", "/lib/terminfo", "/usr/lib/terminfo" }
-- Passed through to the shell when set. Deliberately short: KOReader's own
-- LD_LIBRARY_PATH and friends must not leak into the programs the shell starts.
Session.PASS_ENV = { "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TZ", "TERMINFO", "KHOME" }

local function default_exists(path)
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

-- "xterm" when the system can describe it to programs, else the safe "vt100".
function Session.termName(exists, getenv)
    local dirs = {}
    local custom = getenv("TERMINFO")
    if custom and custom ~= "" then dirs[#dirs + 1] = custom end
    for _, d in ipairs(Session.TERMINFO_DIRS) do dirs[#dirs + 1] = d end
    for _, d in ipairs(dirs) do
        if exists(d .. "/x/xterm") then return "xterm" end
    end
    return "vt100"
end

-- PATH with the KMC tools folder added once, at the end.
function Session.path(current)
    local path = (current and current ~= "") and current or Session.DEFAULT_PATH
    for dir in path:gmatch("[^:]+") do
        if dir == Session.KMC_BIN then return path end
    end
    return path .. ":" .. Session.KMC_BIN
end

function Session.plan(opts)
    opts = opts or {}
    local exists = opts.exists or default_exists
    local getenv = opts.getenv or os.getenv

    local shell = getenv("KHOME_INKTERM_SHELL")
    if not shell or shell == "" then
        shell = exists("/bin/bash") and "/bin/bash" or "/bin/sh"
    end

    local home = getenv("KHOME_INKTERM_HOME")
    if not home or home == "" then
        if opts.is_kindle then
            home = Session.KINDLE_HOME
        else
            home = getenv("HOME")
        end
    end
    if not home or home == "" then home = "/" end

    local env = {}
    for _, name in ipairs(Session.PASS_ENV) do
        local v = getenv(name)
        if v and v ~= "" then env[name] = v end
    end
    env.TERM = Session.termName(exists, getenv)
    env.HOME = home
    env.SHELL = shell
    env.PATH = Session.path(getenv("PATH"))

    return {
        argv = { shell },
        env = env,
        cwd = exists(home) and home or "/",
    }
end

-- Returns a pty (see pty.lua), or nil and a reason.
function Session.start(rows, cols, opts)
    local plan = Session.plan(opts)
    return Pty.spawn(plan.argv, plan.env, rows, cols, plan.cwd)
end

return Session
