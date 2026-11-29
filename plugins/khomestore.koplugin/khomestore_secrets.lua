--[[--
Where the Store keeps a sign-in session between restarts.

One small file, readable only by its owner (mode 600), outside the USB-visible area on
a Kindle. It holds the session token a shop gave us and the account name to show; it
never holds a password, and nothing in here is ever written to the log.

    Secrets.save({ provider = "mock", account = "reader@example.com", token = "…" })
    local session = Secrets.load()   -- the table, or nil
    Secrets.clear()
--]]

local DataStorage = require("datastorage")
local Device = require("device")
local JSON = require("json")
local bit = require("bit")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
require("ffi/posix_h")

local C = ffi.C

local MODE_600 = tonumber("600", 8)
local MODE_700 = tonumber("700", 8)

local Secrets = {
    --- Set to use another file (tests). nil means the default place.
    file = nil,
}

--- The session file: /var/local/khome/store.session on a Kindle, otherwise in
-- KOReader's settings folder. KHOME_STORE_SESSION overrides both.
function Secrets.path()
    if Secrets.file then return Secrets.file end
    local env = os.getenv("KHOME_STORE_SESSION")
    if env and env ~= "" then return env end
    if Device:isKindle() then
        return (os.getenv("KHOME_VAR_LOCAL") or "/var/local") .. "/khome/store.session"
    end
    return DataStorage:getSettingsDir() .. "/khomestore.session"
end

local function chmodPath(path, mode)
    local fd = C.open(path, C.O_RDONLY)
    if fd < 0 then return false end
    local ok = C.fchmod(fd, mode) == 0
    C.close(fd)
    return ok
end

local function ensureDir(path)
    local dir = path:match("^(.*)/[^/]*$")
    if not dir or dir == "" then return true end
    if lfs.attributes(dir, "mode") == "directory" then return true end
    if not util.makePath(dir) then return false end
    -- A folder we made ourselves is ours alone.
    chmodPath(dir, MODE_700)
    return true
end

--- Saves `session` (a flat table of strings). The file is created with mode 600 and
-- its mode is set again before a single byte of the secret is written.
-- @treturn bool true when saved
function Secrets.save(session)
    if type(session) ~= "table" then return false end
    local ok, data = pcall(JSON.encode, session)
    if not ok or type(data) ~= "string" then return false end
    local path = Secrets.path()
    if not ensureDir(path) then
        logger.warn("khomestore: could not make the folder for the session file")
        return false
    end
    local tmp = path .. ".tmp"
    os.remove(tmp)
    local flags = bit.bor(C.O_WRONLY, C.O_CREAT, C.O_TRUNC, C.O_CLOEXEC)
    local fd = C.open(tmp, flags, ffi.cast("int", MODE_600))
    if fd < 0 then
        logger.warn("khomestore: could not create the session file")
        return false
    end
    -- The mode asked of open() is cut down by the umask but never widened; set it
    -- outright anyway, before writing.
    local good = C.fchmod(fd, MODE_600) == 0
    if good then
        local written = 0
        while written < #data do
            local n = tonumber(C.write(fd, ffi.cast("const char *", data) + written, #data - written))
            if n <= 0 then
                good = false
                break
            end
            written = written + n
        end
    end
    if good then C.fsync(fd) end
    C.close(fd)
    if not good or not os.rename(tmp, path) then
        os.remove(tmp)
        logger.warn("khomestore: could not write the session file")
        return false
    end
    return true
end

--- Reads the saved session.
-- @treturn table the session, or nil when there is none (or it can't be read)
function Secrets.load()
    local f = io.open(Secrets.path(), "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    if not data or data == "" then return nil end
    local ok, session = pcall(JSON.decode, data)
    if ok and type(session) == "table" then return session end
    return nil
end

--- Removes the saved session.
function Secrets.clear()
    local path = Secrets.path()
    os.remove(path)
    os.remove(path .. ".tmp")
end

return Secrets
