--[[
KPM (Kindle Package Manager) integration: reads KPM's package database to list
apps, and runs the kpm command-line tool to install, update and remove them.
--]]

local C = require("khome_common")
local logger = require("logger")
local _ = require("gettext")

local P = C.paths

local K = {}

-- Packages khome won't touch through KPM while KOReader is running.
-- (Replacing KOReader's own files under it is a bad idea; use the updater instead.)
K.protected = { koreader = true }

function K.isInstalled()
    return C.exists(P.kpm)
end

function K.hasIndex()
    return C.exists(P.kpm_db)
end

local function vnum(s)
    local a, b, c = tostring(s or ""):match("^(%d+)%.(%d+)%.(%d+)")
    return tonumber(a) or 0, tonumber(b) or 0, tonumber(c) or 0
end

-- 1 if a > b, -1 if a < b, 0 if equal
function K.compareVersions(a, b)
    local a1, a2, a3 = vnum(a)
    local b1, b2, b3 = vnum(b)
    if a1 ~= b1 then return a1 > b1 and 1 or -1 end
    if a2 ~= b2 then return a2 > b2 and 1 or -1 end
    if a3 ~= b3 then return a3 > b3 and 1 or -1 end
    return 0
end

local LIST_SQL = [[
SELECT p.id, p.name, p.author, p.description, p.repository,
  (SELECT a.version_major || '.' || a.version_minor || '.' || a.version_patch
     FROM artifacts a WHERE a.repository = p.repository AND a.id = p.id
     ORDER BY a.version_major DESC, a.version_minor DESC, a.version_patch DESC LIMIT 1),
  (SELECT i.version_major || '.' || i.version_minor || '.' || i.version_patch
     FROM installed_packages i WHERE i.id = p.id)
FROM packages p
UNION ALL
SELECT i.id, i.name, i.author, i.description, i.repository, NULL,
  i.version_major || '.' || i.version_minor || '.' || i.version_patch
FROM installed_packages i WHERE i.id NOT IN (SELECT id FROM packages)
]]

--[[
Returns a list of packages sorted by name:
  { id, name, author, description, repository, latest, installed, upgradable, protected }
or nil and an error message.
--]]
function K.list()
    if not K.hasIndex() then
        return nil, _("KPM has no package list yet. Use \"Refresh package list\".")
    end
    local ok_req, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok_req then
        return nil, _("KOReader's SQLite library isn't available.")
    end
    local ok_open, conn = pcall(SQ3.open, P.kpm_db, "ro")
    if not ok_open or not conn then
        return nil, _("Couldn't open KPM's package database.")
    end
    local ok_exec, res, n = pcall(conn.exec, conn, LIST_SQL)
    pcall(conn.close, conn)
    if not ok_exec then
        logger.warn("khome: KPM query failed:", res)
        return nil, _("KPM's package database has an unexpected format (newer KPM?).")
    end
    local list = {}
    for row = 1, (n or 0) do
        local function col(i)
            local v = res[i] and res[i][row]
            return v ~= nil and tostring(v) or nil
        end
        local pkg = {
            id = col(1), name = col(2), author = col(3), description = col(4),
            repository = col(5), latest = col(6), installed = col(7),
        }
        if pkg.id then
            pkg.name = (pkg.name and pkg.name ~= "") and pkg.name or pkg.id
            pkg.upgradable = pkg.installed ~= nil and pkg.latest ~= nil
                and K.compareVersions(pkg.latest, pkg.installed) > 0
            pkg.protected = K.protected[pkg.id] or false
            pkg.launchable = C.exists(P.kpm_pkgs .. "/" .. pkg.id .. "/launch.sh")
            table.insert(list, pkg)
        end
    end
    table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
    return list
end

function K.command(...)
    local parts = { C.shellQuote(P.kpm) }
    for _i, a in ipairs({ ... }) do
        table.insert(parts, C.shellQuote(a))
    end
    return table.concat(parts, " ")
end

return K
