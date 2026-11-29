--[[
khome's version, separate from the KOReader engine it is built on.

A release is tagged vMAJOR.MINOR.PATCH. The build writes it to the file "khome-version"
next to KOReader's own "git-rev":

    v1.2.0                 the release 1.2.0
    v1.2.0-5-gabc1234      five changes after 1.2.0
    v1.3.0-dev-gabc1234    on the way to 1.3.0 (older than the release 1.3.0)

    local Version = require("khome_version")
    Version.current()                 -- "v1.2.0", or nil when run from a plain checkout
    Version.pretty("v1.2.0-5-gabc")   -- "1.2.0 (test build)"
    Version.compare("v1.10.0", "v1.9.3")  -- 1
    Version.display()                 -- "khome 1.2.0 (engine: KOReader 2026.07)"
--]]

local T = require("ffi/util").template
local _ = require("gettext")

local Version = {}

--- Splits a version into { major, minor, patch, extra }.
-- extra is 0 for a release, the number of changes since it for a later build, and -1
-- for a "-dev" build made before that release existed. Anything unreadable is 0.
function Version.parse(v)
    if type(v) ~= "string" then return { 0, 0, 0, 0 } end
    v = v:gsub("^%s*v?", ""):gsub("%s+$", "")
    local core, rest = v:match("^([^-]*)%-?(.*)$")
    local major, minor, patch = core:match("^(%d+)%.?(%d*)%.?(%d*)")
    local extra = 0
    if rest:sub(1, 3) == "dev" then
        extra = -1
    elseif rest ~= "" then
        extra = tonumber(rest:match("^(%d+)")) or 0
    end
    return { tonumber(major) or 0, tonumber(minor) or 0, tonumber(patch) or 0, extra }
end

--- 1 if a is newer than b, -1 if older, 0 if the same.
function Version.compare(a, b)
    local pa, pb = Version.parse(a), Version.parse(b)
    for i = 1, 4 do
        if pa[i] ~= pb[i] then return pa[i] > pb[i] and 1 or -1 end
    end
    return 0
end

--- True for the tag of a khome release (v1.2.3), false for anything else, such as an
-- upstream KOReader tag (v2026.07).
function Version.isRelease(tag)
    if type(tag) ~= "string" then return false end
    local major = tag:match("^v(%d+)%.%d+%.%d+$")
    return major ~= nil and #major <= 3
end

--- The installed khome version ("v1.2.0"), or nil.
-- `path` is for tests; by default the file is looked for where KOReader runs from.
function Version.current(path)
    local f = io.open(path or "khome-version", "r")
    if not f then return nil end
    local line = f:read("*l")
    f:close()
    if not line then return nil end
    line = line:gsub("%s+", "")
    if line == "" then return nil end
    return "v" .. line:gsub("^v", "")
end

--- A version the way people read it: "1.2.0", or "1.2.0 (test build)".
function Version.pretty(v)
    if not v then return _("unknown") end
    local p = Version.parse(v)
    local text = string.format("%d.%d.%d", p[1], p[2], p[3])
    if p[4] ~= 0 then
        return T(_("%1 (test build)"), text)
    end
    return text
end

--- The KOReader version underneath, like "2026.07".
function Version.engine()
    local ok, short = pcall(function()
        local short = require("version"):getShortVersion()
        -- Drop the count of changes since the release: "2026.07.1-45" -> "2026.07.1"
        return (short:gsub("%-%d+$", ""))
    end)
    if ok and short and short ~= "" then return short end
    return _("unknown")
end

--- "khome 1.2.0 (engine: KOReader 2026.07)"
function Version.display()
    return T(_("khome %1 (engine: KOReader %2)"), Version.pretty(Version.current()), Version.engine())
end

return Version
