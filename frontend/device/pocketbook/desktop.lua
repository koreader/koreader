-- PocketBook documents its Applications menu in the _comment fields of view.json.
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local posix = require("ffi/posix")
local rapidjson = require("rapidjson")
local util = require("util")
local C = ffi.C

local Desktop = {}
local launcher = "applications/koreader.app"
local icon = "applications/koreader/pocketbook/koreader.bmp"
local focused_icon = "applications/koreader/pocketbook/koreader_f.bmp"

local function isJSONType(value, kind)
    local mt = getmetatable(value)
    return mt and mt.__jsontype == kind
end

-- RapidJSON keeps duplicate keys in the DOM, but drops them in a Lua table.
-- Each dropped member loses at least its ':' separator. Colons inside strings
-- are identical in both serializations, regardless of key order or number format.
local function hasDuplicateKeys(doc, menu)
    local _, all = doc:stringify():gsub(":", "")
    local _, unique = rapidjson.encode(menu):gsub(":", "")
    return all ~= unique
end

local function addIcon(original, path)
    -- Use JSON pointers so unrelated values (including 64-bit integers) stay in the DOM.
    local doc = rapidjson.Document()
    if original:find("%z") or not doc:parse(original) then return end
    local menu = doc:get("")
    if not isJSONType(menu, "object") or not isJSONType(menu.view, "object") then return end
    local apps, groups = menu.applications, menu.view.groups
    if not isJSONType(apps, "object") or not isJSONType(groups, "array") then return end

    -- The firmware discovers .app files without writing definitions here (e.g., on PB710).
    -- Treat any explicit definition, even a hidden one, as owned by the user or a store.
    for key, app in pairs(apps) do
        if key:lower() == "u_koreader" or key:lower() == "ur_koreader" then return end
        if type(app) == "table" and type(app.path) == "string"
                and ffiUtil.basename(app.path):lower() == "koreader.app" then return end
    end

    local general, slot
    for i, group in ipairs(groups) do
        if type(group) ~= "table" or type(group.title) ~= "string" then return end
        if group.apps ~= nil and not isJSONType(group.apps, "array") then return end
        if group.title == "@General" then
            if general then return end
            general = i
        end
        for j, key in ipairs(group.apps or {}) do
            if type(key) ~= "string" or key:lower() == "u_koreader" then return end
            -- A group can refer to an auto-discovered app by its UR_ ID.
            -- Only replace a bare reference in General, keeping its position.
            if key:lower() == "ur_koreader" then
                if slot or group.title ~= "@General" then return end
                slot = j
            end
        end
    end
    if not general or hasDuplicateKeys(doc, menu) then return end

    local list = groups[general].apps or {}
    list[slot or #list + 1] = "U_koreader"
    doc:set("/view/groups/" .. (general - 1) .. "/apps", list)
    -- Set fields in a fixed order so a staged menu is reproducible across processes.
    -- The executable path is absolute, but icon paths are relative to user storage.
    doc:set("/applications/U_koreader/title", "KOReader")
    doc:set("/applications/U_koreader/path", path)
    doc:set("/applications/U_koreader/icon/path", icon)
    doc:set("/applications/U_koreader/focused_icon/path", focused_icon)
    return doc:stringify({ pretty = true }) .. "\n"
end

local function attributes(path)
    local attr, err, errno = lfs.symlinkattributes(path)
    if not attr and errno ~= 2 then error(err) end -- ENOENT
    return attr
end

local function matches(path, data, permissions)
    local attr = attributes(path)
    return attr and attr.mode == "file" and attr.permissions == permissions
        and attr.size == #data and assert(util.readFromFile(path, "rb")) == data
end

-- Only publish complete files. A crash during a write leaves an unrelated
-- temporary file, never a partial backup or a partial menu to resume from.
local function stage(path, data, permissions)
    local tmp = path .. ".XXXXXX.tmp"
    local name = ffi.new("char[?]", #tmp + 1, tmp)
    local fd = C.mkstemps(name, 4)
    if fd < 0 then error(posix.strerror()) end
    tmp = ffi.string(name)
    local ok, err = pcall(posix.write, fd, data, #data, true)
    -- On VFAT the mount may give every file the right permissions but make
    -- root the owner. The unprivileged reader cannot chmod even to that mode.
    if ok and lfs.attributes(tmp, "permissions") ~= permissions then
        local mode = tonumber((permissions:gsub("[rwx]", "1"):gsub("-", "0")), 2)
        if C.fchmod(fd, mode) ~= 0 then ok, err = false, posix.strerror() end
    end
    if ok then ok, err = ffiUtil.fsyncOpenedFile(fd, true) end
    if C.close(fd) ~= 0 then ok, err = false, posix.strerror() end
    if ok and not attributes(path) then
        ok, err = os.rename(tmp, path)
        if ok then return true end
    end
    os.remove(tmp)
    error(err or "Applications menu changed during installation")
end

local function install(root, path, file, attr)
    -- Serialize KOReader instances. The firmware doesn't take this lock.
    assert(lfs.lock(file, "w"))
    local backup, pending = path .. ".koreader.bak", path .. ".koreader.pending"
    -- Renaming pending over view.json commits the change and consumes the
    -- pending marker in one step. A backup alone means never re-add the icon.
    local has_backup, has_pending = attributes(backup), attributes(pending)
    if has_backup and not has_pending then
        -- Also covers a failed directory sync after the final rename.
        return assert(ffiUtil.fsyncDirectory(path))
    end
    for _, name in ipairs({ launcher, icon, focused_icon }) do
        local asset = lfs.attributes(root .. "/" .. name)
        if not asset or asset.mode ~= "file" or asset.size == 0 then return false end
    end
    -- Closing *any* descriptor for view.json would release the POSIX lock.
    -- Read twice on this handle, bypassing stdio's buffer on the second read.
    assert(file:setvbuf("no"))
    local original = assert(file:read(attr.size + 1))
    if #original ~= attr.size then return false end
    local updated = addIcon(original, root .. "/" .. launcher)
    if not updated then
        logger.dbg("PocketBook: skipping customized or unsupported Applications menu")
        return true
    end
    local permissions = attr.permissions
    if (has_pending and not matches(pending, updated, permissions))
            or (has_backup and not matches(backup, original, permissions)) then
        logger.dbg("PocketBook: not resuming a stale Applications menu update")
        return true
    end
    if not has_pending then stage(pending, updated, permissions) end
    if not has_backup then stage(backup, original, permissions) end
    assert(ffiUtil.fsyncDirectory(path))
    if not matches(backup, original, permissions) or not matches(pending, updated, permissions) then return false end
    local current = attributes(path)
    if not current or current.ino ~= attr.ino or current.permissions ~= permissions then return false end
    assert(file:seek("set"))
    if file:read(attr.size + 1) ~= original then return false end
    assert(os.rename(pending, path))
    assert(ffiUtil.fsyncDirectory(path))
    logger.info("PocketBook: added KOReader to the Applications menu")
    return true
end

-- Return false for a transient failure: don't mark this build as checked yet.
function Desktop.installIcon(root)
    local path = root .. "/system/config/desktop/view.json"
    local attr = attributes(path)
    if not attr or attr.size == 0 then return false end
    if attr.mode ~= "file" or attr.size > 256 * 1024 or not attr.permissions:find("w") then return true end
    local file = assert(io.open(path, "r+b"))
    local ok, done = pcall(install, root, path, file, attr)
    file:close()
    if not ok then error(done) end
    return done
end

return Desktop
