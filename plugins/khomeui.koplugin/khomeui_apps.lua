--[[
The Apps tab: the tools that come with khome, apps from the Kindle's package manager
(KPM), and add-ons.

The logic lives in the khome plugin (khome_kpm, khome_common); this file is the screens.
Everything is visible to everyone; nothing here is needed for reading.
--]]

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local Kit = require("khomekit")
local Shell = require("khomeui_shell")

local Apps = {}

-- Modules of the khome plugin. Its folder is only on the path once every plugin has
-- loaded, so they are fetched when first needed. Returns nil when it is turned off.
local function mod(name)
    local ok, m = pcall(require, name)
    return ok and m or nil
end

local function khomePlugin(shell)
    return shell and shell.ui and shell.ui.khome
end

-- ----------------------------------------------------------------------------
-- Tools

function Apps.openTerminal(shell)
    if shell.ui and shell.ui.inkterm then
        UIManager:broadcastEvent(Event:new("InkTermOpen"))
    else
        Kit.error(_("The terminal is turned off."), _("Turn it on under Add-ons below and restart."))
    end
end

--- Jobman (by KindleTweaks) draws on the screen by itself, so khome steps aside for it.
function Apps.jobmanState()
    local C = mod("khome_common")
    if not C then return "unavailable" end
    if not C.exists(C.paths.us .. "/jobman/jobman") then return "missing" end
    if not C.iskhomeSession() then return "unavailable" end
    return "ready"
end

function Apps.openJobman(shell)
    local state = Apps.jobmanState()
    if state == "missing" then
        Kit.message(_("Jobman isn't installed on this Kindle. It is a separate tool by KindleTweaks for looking after a jailbroken Kindle."))
        return
    elseif state ~= "ready" then
        Kit.message(_("Jobman opens on a Kindle running khome."))
        return
    end
    Kit.confirm{
        text = _("Open Jobman?\n\nkhome closes while Jobman is open, and comes back when you leave it."),
        ok_text = _("Open"),
        on_ok = function()
            local C = mod("khome_common")
            C.writeFile(C.paths.handoff, "fb:jobman\n")
            shell.ui:handleEvent(Event:new("Exit"))
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Apps from KPM

--- One short phrase for a package's row.
function Apps.packageState(pkg)
    if pkg.protected then return _("Part of khome") end
    if pkg.upgradable then return _("Update ready") end
    if pkg.installed then return _("Installed") end
    return _("Not installed")
end

function Apps.packagePage(shell, pkg)
    local plugin = khomePlugin(shell)
    return Kit.Page:new{
        title = pkg.name,
        rows = function()
            local rows = {}
            if pkg.description and pkg.description ~= "" then
                table.insert(rows, Kit.textRow(pkg.description))
            end
            table.insert(rows, Kit.row{ title = _("Made by"), value = pkg.author or _("unknown") })
            table.insert(rows, Kit.row{ title = _("Installed version"), value = pkg.installed or _("not installed") })
            if pkg.latest then
                table.insert(rows, Kit.row{ title = _("Newest version"), value = pkg.latest })
            end
            if pkg.protected then
                table.insert(rows, Kit.textRow(_("This one is part of khome. It is kept up to date by khome's own updates.")))
                return rows
            end
            if not plugin then return rows end
            if not pkg.installed then
                table.insert(rows, Kit.row{
                    title = _("Install"), subtitle = _("Downloads the app. Needs Wi-Fi."), chevron = true,
                    on_tap = function() Kit.pop() plugin:installPackage(pkg, _("Installing")) end,
                })
            else
                if pkg.upgradable then
                    table.insert(rows, Kit.row{
                        title = T(_("Update to %1"), pkg.latest), subtitle = _("Needs Wi-Fi."), chevron = true,
                        on_tap = function() Kit.pop() plugin:installPackage(pkg, _("Updating")) end,
                    })
                end
                if pkg.launchable then
                    table.insert(rows, Kit.row{
                        title = _("Open"), subtitle = _("khome steps aside while the app is open."), chevron = true,
                        on_tap = function() plugin:openApp(pkg) end,
                    })
                end
                table.insert(rows, Kit.row{
                    title = _("Remove"), subtitle = _("Takes the app off this Kindle."), chevron = true,
                    on_tap = function() Kit.pop() plugin:uninstallPackage(pkg) end,
                })
            end
            return rows
        end,
    }
end

function Apps.kpmRows(shell, rows)
    local KPM = mod("khome_kpm")
    local plugin = khomePlugin(shell)
    table.insert(rows, Kit.sectionHeader(_("More apps")))
    if not (KPM and plugin) then
        table.insert(rows, Kit.textRow(_("More apps are available on a Kindle running khome.")))
        return
    end
    if not KPM.isInstalled() then
        table.insert(rows, Kit.textRow(_("This Kindle has no app manager. Recent jailbreaks include one, called KPM; older ones don't.")))
        return
    end
    local list, err = KPM.list()
    table.insert(rows, Kit.row{
        title = _("Look for new apps and updates"),
        subtitle = _("Fetches the latest list of apps. Needs Wi-Fi."),
        chevron = true,
        on_tap = function() plugin:runKpm(_("Looking for apps"), "update") end,
    })
    if not list then
        table.insert(rows, Kit.textRow(err))
        return
    end
    local updates = 0
    for _i, pkg in ipairs(list) do
        if pkg.upgradable and not pkg.protected then updates = updates + 1 end
    end
    if updates > 0 then
        table.insert(rows, Kit.row{
            title = T(_("Update all apps (%1)"), updates),
            subtitle = _("Installs the newest version of every app that has one."),
            chevron = true,
            on_tap = function() plugin:updateAllApps() end,
        })
    end
    for _i, pkg in ipairs(list) do
        table.insert(rows, Kit.row{
            title = pkg.name,
            subtitle = pkg.description,
            value = Apps.packageState(pkg),
            chevron = true,
            on_tap = function() Kit.push(Apps.packagePage(shell, pkg)) end,
        })
    end
    if #list == 0 then
        table.insert(rows, Kit.textRow(_("The list of apps is empty. Tap \"Look for new apps and updates\".")))
    end
end

-- ----------------------------------------------------------------------------
-- Add-ons (KOReader plugins)

-- Add-ons that are part of khome itself: turning these off takes away whole screens.
local OWN = { khome = true, khomeui = true, khomestore = true, inkterm = true }

--- Sorted list of { name, title, description, enabled, own } for every add-on found.
function Apps.addons()
    local PluginLoader = require("pluginloader")
    local enabled, disabled = PluginLoader:loadPlugins()
    local list = {}
    local function add(plugins, is_enabled)
        for _i, p in ipairs(plugins or {}) do
            if p.name then
                table.insert(list, {
                    name = p.name,
                    title = p.fullname or p.name,
                    description = p.description,
                    enabled = is_enabled,
                    own = OWN[p.name] or false,
                })
            end
        end
    end
    add(enabled, true)
    add(disabled, false)
    table.sort(list, function(a, b) return a.title:lower() < b.title:lower() end)
    return list
end

--- Turns an add-on on or off for the next start.
function Apps.setAddon(name, on)
    local disabled = G_reader_settings:readSetting("plugins_disabled") or {}
    disabled[name] = (not on) or nil
    G_reader_settings:saveSetting("plugins_disabled", disabled)
end

function Apps.addonsPage()
    local changed = false
    local pending = {}
    return Kit.Page:new{
        title = _("Add-ons"),
        rows = function(page)
            local rows = {
                Kit.textRow(_("Add-ons are extra features. Turning one off or on takes effect the next time khome starts.")),
            }
            if changed then
                table.insert(rows, Kit.row{
                    title = _("Restart khome now"), subtitle = _("Applies your changes."), chevron = true,
                    on_tap = function() UIManager:restartKOReader() end,
                })
            end
            for _i, addon in ipairs(Apps.addons()) do
                local on = pending[addon.name]
                if on == nil then on = addon.enabled end
                if addon.own then
                    table.insert(rows, Kit.row{
                        title = addon.title, subtitle = addon.description, value = _("Part of khome"),
                    })
                else
                    table.insert(rows, Kit.toggleRow{
                        title = addon.title,
                        subtitle = addon.description,
                        checked_func = function() return on end,
                        on_change = function(checked)
                            pending[addon.name] = checked
                            Apps.setAddon(addon.name, checked)
                            local first = not changed
                            changed = true
                            if first then page:update() end
                        end,
                    })
                end
            end
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------

function Apps.rows(shell)
    local rows = {
        Kit.sectionHeader(_("Tools")),
        Kit.row{
            title = _("Terminal"),
            subtitle = _("A command line, for people who want one."),
            chevron = true,
            on_tap = function() Apps.openTerminal(shell) end,
        },
        Kit.row{
            title = _("Jobman"),
            subtitle = _("Looks after a jailbroken Kindle: updates, battery, remote access. By KindleTweaks."),
            chevron = true,
            on_tap = function() Apps.openJobman(shell) end,
        },
        Kit.row{
            title = _("Add-ons"),
            subtitle = _("Turn extra features on or off."),
            chevron = true,
            on_tap = function() Kit.push(Apps.addonsPage()) end,
        },
    }
    Apps.kpmRows(shell, rows)
    return rows
end

function Apps.build(shell, width, height)
    return Kit.List:new{ width = width, height = height, rows = Apps.rows(shell) }
end

Shell:registerTab{
    id = "apps",
    title = _("Apps"),
    icon = "apps",
    order = 40,
    build = Apps.build,
}

return Apps
