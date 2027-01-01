-- PocketBook documents its Applications menu in the _comment fields of view.json.
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local rapidjson = require("rapidjson")
local util = require("util")

local Desktop = {}
local launcher = "applications/koreader.app"
local icon = "applications/koreader/koreader.bmp"
local focused_icon = "applications/koreader/koreader_f.bmp"

local function isJSONType(value, kind)
    local mt = getmetatable(value)
    return mt and mt.__jsontype == kind
end

local function addIcon(original, path)
    -- Use JSON pointers so unrelated values (including 64-bit integers) stay in the DOM.
    local doc = rapidjson.Document()
    if original:find("%z") or not doc:parse(original) then return end
    local apps, groups = doc:get("/applications"), doc:get("/view/groups")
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
    if not general then return end

    local list = groups[general].apps or {}
    list[slot or #list + 1] = "U_koreader"
    doc:set("/view/groups/" .. (general - 1) .. "/apps", list)
    -- The executable path is absolute, but icon paths are relative to user storage.
    doc:set("/applications/U_koreader", {
        title = "KOReader",
        path = path,
        icon = { path = icon },
        focused_icon = { path = focused_icon },
    })
    return doc:stringify({ pretty = true }) .. "\n"
end

local function writeNew(path, data)
    local file, open_err = io.open(path, "wbx")
    if not file then return nil, open_err end
    local ok, err = file:write(data)
    if ok then ok, err = file:flush() end
    if ok then ok, err = ffiUtil.fsyncOpenedFile(file, true) end
    local closed, close_err = file:close()
    if not ok or not closed then
        os.remove(path)
        return nil, err or close_err
    end
    return true
end

function Desktop.installIcon(root)
    local path = root .. "/system/config/desktop/view.json"
    local backup = path .. ".koreader.bak"
    -- A backup also marks a previous install, even if the user later removed the icon.
    if util.pathExists(backup) then return end
    local attr = lfs.symlinkattributes(path)
    if not attr or attr.mode ~= "file" or attr.size > 256 * 1024 then return end
    for _, name in ipairs({ launcher, icon, focused_icon }) do
        local file = lfs.attributes(root .. "/" .. name)
        if not file or file.mode ~= "file" or file.size == 0 then return end
    end
    local original = assert(util.readFromFile(path, "rb"))
    if #original ~= attr.size then return end
    local updated = addIcon(original, root .. "/" .. launcher)
    if not updated then
        logger.dbg("PocketBook: skipping customized or unsupported Applications menu")
        return
    end

    -- Use a fresh name so an interrupted write can't block the next attempt.
    local tmp = path .. ".koreader." .. require("random").uuid() .. ".tmp"
    assert(writeNew(tmp, updated))
    -- Save the original before replacing the live menu. Check for concurrent edits.
    local ok, err = writeNew(backup, original)
    if not ok then
        os.remove(tmp)
        error(err)
    end
    ok, err = ffiUtil.fsyncDirectory(path)
    if ok and util.readFromFile(path, "rb") ~= original then
        ok, err = false, "Applications menu changed during installation"
    end
    if ok then ok, err = os.rename(tmp, path) end
    if not ok then
        os.remove(tmp)
        os.remove(backup)
        error(err)
    end
    assert(ffiUtil.fsyncDirectory(path))
    logger.info("PocketBook: added KOReader to the Applications menu")
end

return Desktop
