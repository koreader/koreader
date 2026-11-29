--[[
Shared helpers for the khome plugin: paths, file reading, and running
shell commands in the background without freezing KOReader.
--]]

local InfoMessage = require("ui/widget/infomessage")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local env = os.getenv

local C = {}

-- Paths can be overridden with environment variables for testing off-device.
C.paths = {
    us            = env("KHOME_US") or "/mnt/us",
    var_tmp       = env("KHOME_VAR_TMP") or "/var/tmp",
    var_local     = env("KHOME_VAR_LOCAL") or "/var/local",
    etc_upstart   = env("KHOME_ETC_UPSTART") or "/etc/upstart",
    kpm           = env("KHOME_KPM") or "/var/local/kmc/bin/kpm",
    usid          = env("KHOME_USID") or "/proc/usid",
    prettyversion = env("KHOME_PRETTYVERSION") or "/etc/prettyversion.txt",
}
local P = C.paths
P.khome_dir  = P.us .. "/khome"
P.kill_switch = P.us .. "/KHOME_OFF"
P.log         = P.khome_dir .. "/khome.log"
P.khomeupdate    = P.khome_dir .. "/bin/khomeupdate.sh"
P.khomectl    = P.khome_dir .. "/bin/khomectl.sh"
P.conf        = P.etc_upstart .. "/khome.conf"
P.fails       = P.var_local .. "/khome/fails"
P.handoff     = P.var_tmp .. "/khome.handoff"
P.kpm_db      = env("KHOME_KPM_DB") or (P.us .. "/kmc/kpm/kpm.db")
P.kpm_pkgs    = env("KHOME_KPM_PKGS") or (P.us .. "/kmc/kpm/packages")

function C.exists(path)
    return path ~= nil and lfs.attributes(path, "mode") ~= nil
end

function C.readFirstLine(path)
    local f = path and io.open(path, "r")
    if not f then return nil end
    local line = f:read("*l")
    f:close()
    return line
end

function C.readAll(path)
    local f = path and io.open(path, "r")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

function C.writeFile(path, data)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(data)
    f:close()
    return true
end

-- Run a command and return its output (blocking; only for quick commands).
function C.popen(cmd)
    local h = io.popen(cmd .. " 2>/dev/null")
    if not h then return "" end
    local out = h:read("*a") or ""
    h:close()
    return out
end

function C.shellQuote(s)
    return util.shell_escape({ s })
end

-- Only plain package ids go anywhere near a shell.
function C.isSafeId(id)
    return type(id) == "string" and id ~= "" and not id:find("[^%w_%.%-]")
end

function C.stripAnsi(s)
    return (s:gsub("\27%[[%d;]*[A-Za-z]", ""))
end

function C.showText(title, text)
    UIManager:show(TextViewer:new{
        title = title,
        text = (text and text ~= "") and text or _("(no output)"),
        text_type = "file_content",
    })
end

--[[
Run a shell command in the background and call on_done(exit_code, output) when it
finishes, without showing anything. KOReader stays usable meanwhile.
--]]
local job_counter = 0
function C.runQuiet(cmd, on_done)
    job_counter = job_counter + 1
    local base = string.format("%s/khome-job.%d.%d", P.var_tmp, os.time(), job_counter)
    local out, rc, rc_tmp = base .. ".log", base .. ".rc", base .. ".rc.tmp"
    local shell = string.format("( ( %s ) </dev/null >%s 2>&1; echo $? >%s; mv -f %s %s ) >/dev/null 2>&1 &",
        cmd, C.shellQuote(out), C.shellQuote(rc_tmp), C.shellQuote(rc_tmp), C.shellQuote(rc))
    logger.dbg("khome: running", cmd)
    os.execute(shell)

    local function poll()
        local code = C.readFirstLine(rc)
        if not code then
            UIManager:scheduleIn(1, poll)
            return
        end
        local output = C.stripAnsi(C.readAll(out) or "")
        os.remove(out)
        os.remove(rc)
        if on_done then on_done(tonumber(code) or -1, output) end
    end
    UIManager:scheduleIn(1, poll)
end

--[[
The same, with a "working" message on screen until it is done. Tapping the message
away doesn't stop the command.
--]]
function C.runJob(title, cmd, on_done)
    local info = InfoMessage:new{ text = title }
    UIManager:show(info)
    C.runQuiet(cmd, function(code, output)
        UIManager:close(info)
        if on_done then on_done(code, output) end
    end)
end

function C.iskhomeSession()
    return env("KHOME") == "1"
end

return C
