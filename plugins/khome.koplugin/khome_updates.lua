--[[
khome updates, for the Updates screen.

There is one updater: khomeupdate.sh, run by the supervisor while khome is stopped.
This module only asks it where things stand, remembers the answer, and hands over.

    local Updates = require("khome_updates")
    Updates.check(function(info) ... end)   -- asks the release channel (needs Wi-Fi)
    Updates.known()                         -- what the last check found, without asking
    Updates.available()                     -- true when a newer release is known (badge)
    Updates.install(ui)                     -- confirm, then hand over to the supervisor
    Updates.backgroundCheck()               -- quiet check, at most once a day

`info` is a table:
    state      "uptodate" | "update" | "missing" | "wrongbuild" | "offline" | "foreign"
               | "unavailable" (not a khome installation: nothing to ask)
    installed  "v1.2.0" or nil        latest  "v1.3.0" or nil
    notes      release notes of the latest release (plain text), or nil
    summary    one sentence for the user
--]]

local C = require("khome_common")
local Version = require("khome_version")
local T = require("ffi/util").template
local _ = require("gettext")

local P = C.paths

local Updates = {}

Updates.CHECK_EVERY = 24 * 3600

local function settings()
    return G_reader_settings
end

--- Turns the updater's "key=value" lines into a table.
function Updates.parseMachine(output)
    local info = {}
    for line in (output or ""):gmatch("[^\r\n]+") do
        local k, v = line:match("^(%w+)=(.*)$")
        if k then info[k] = v ~= "" and v or nil end
    end
    return info
end

--- Reads the release notes out of the release description GitHub returned.
function Updates.readNotes(path)
    local data = path and C.readAll(path)
    if not data or data == "" then return nil end
    local ok, json = pcall(require, "rapidjson")
    if not ok then return nil end
    local ok_decode, release = pcall(json.decode, data)
    if not ok_decode or type(release) ~= "table" or type(release.body) ~= "string" then return nil end
    local notes = release.body:gsub("\r\n", "\n"):gsub("^%s+", ""):gsub("%s+$", "")
    if notes == "" then return nil end
    return notes
end

--- One sentence saying where things stand.
function Updates.summarise(info)
    local state = info.state
    if state == "update" then
        return T(_("Update to %1 is ready to install."), Version.pretty(info.latest))
    elseif state == "uptodate" then
        return _("khome is up to date.")
    elseif state == "offline" then
        return _("Couldn't check for updates. Connect to Wi-Fi and try again.")
    elseif state == "missing" or state == "wrongbuild" then
        return T(_("khome %1 needs to be installed again for this Kindle."), Version.pretty(info.latest))
    elseif state == "foreign" then
        return _("The update server offered something that isn't khome. Nothing was changed.")
    end
    return _("Updates are installed from a Kindle running khome.")
end

local function finish(info)
    info.summary = Updates.summarise(info)
    return info
end

--- True on a Kindle that has khome's updater.
function Updates.supported()
    return C.exists(P.khomeupdate)
end

--- Asks the release channel. Calls back with `info` (never fails: see state).
function Updates.check(callback)
    if not Updates.supported() then
        callback(finish({ state = "unavailable", installed = Version.current() }))
        return
    end
    C.runQuiet("/bin/sh " .. C.shellQuote(P.khomeupdate) .. " check --machine", function(_code, output)
        local info = Updates.parseMachine(output)
        info.state = info.state or "offline"
        info.installed = info.installed or Version.current()
        if info.latest and not Version.isRelease(info.latest) then
            info.state = "foreign"
        end
        if info.state == "update" or info.state == "missing" or info.state == "wrongbuild" then
            info.notes = Updates.readNotes(info.notes)
        else
            info.notes = nil
        end
        Updates.remember(info)
        callback(finish(info))
    end)
end

--- Keeps the outcome of a check for the badge and for opening the screen offline.
function Updates.remember(info)
    if info.state == "offline" or info.state == "unavailable" then return end
    settings():saveSetting("khome_update_known", {
        state = info.state,
        installed = info.installed,
        latest = info.latest,
        notes = info.notes,
        time = os.time(),
    })
end

--- What the last successful check found, or nil. Forgets it once it is out of date
-- (the installed version changed since).
function Updates.known()
    local known = settings():readSetting("khome_update_known")
    if type(known) ~= "table" then return nil end
    local current = Version.current()
    if known.installed ~= current then
        -- An update (or a reinstall) happened since: only still true if a newer release is known.
        if not (known.latest and current and Version.compare(known.latest, current) > 0) then
            settings():delSetting("khome_update_known")
            return nil
        end
        known.installed = current
        known.state = "update"
    end
    return finish({
        state = known.state, installed = known.installed, latest = known.latest,
        notes = known.notes, time = known.time,
    })
end

--- True when a newer release is known: show the gentle badge.
function Updates.available()
    local known = Updates.known()
    return known ~= nil and known.state == "update"
end

--- A quiet check, at most once a day, for when Wi-Fi comes up. Never shows anything.
function Updates.backgroundCheck(callback)
    if not Updates.supported() then return false end
    local last = settings():readSetting("khome_update_checked") or 0
    local now = os.time()
    if now - last < Updates.CHECK_EVERY and now >= last then return false end
    settings():saveSetting("khome_update_checked", now)
    Updates.check(function(info)
        if callback then callback(info) end
    end)
    return true
end

--- Installs the latest release: khome closes, the supervisor updates and starts it again.
-- Asks first, and says so when a book is open. `ui` is the running FileManager or ReaderUI.
function Updates.install(ui, info)
    local Device = require("device")
    local UIManager = require("ui/uimanager")
    local ConfirmBox = require("ui/widget/confirmbox")
    local InfoMessage = require("ui/widget/infomessage")
    if not (Device.khomeRequest and C.iskhomeSession() and Updates.supported()) then
        UIManager:show(InfoMessage:new{
            text = _("Updates are installed from a Kindle running khome."),
        })
        return false
    end
    local version = info and info.latest and Version.pretty(info.latest)
    local text = version and T(_("Install khome %1 now?"), version) or _("Install the khome update now?")
    text = text .. "\n\n" .. _("khome closes, updates itself and starts again. This takes a few minutes; keep the Kindle on Wi-Fi.")
    if ui and ui.document then
        text = text .. "\n\n" .. _("Your book will be closed. Your place is saved.")
    end
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = _("Install"),
        ok_callback = function()
            if Device:khomeRequest("update") then
                UIManager:broadcastEvent(require("ui/event"):new("Close"))
                UIManager:flushSettings()
                UIManager:quit(0)
            end
        end,
    })
    return true
end

return Updates
