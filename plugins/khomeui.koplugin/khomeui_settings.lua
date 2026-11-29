--[[
The Settings tab, in plain language. Every row says in one line what it does.

Sections: Wi-Fi, Display, Reading, Sleep screen, Storage, Battery, About this Kindle,
Updates, Backup and restore, Apps and tools, Restart and power.

The logic is in the khome plugin (khome_system, khome_updates, khome_version); this
file is the screens. Off a Kindle (the emulator) every section still opens, and says
so where something only works on the device.
--]]

local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local Kit = require("khomekit")
local Quick = require("khomeui_quick")
local Shell = require("khomeui_shell")

local Settings = {}

-- Modules of the khome plugin: fetched when first needed (its folder is on the path
-- only once every plugin has loaded). nil when that plugin is turned off.
local function mod(name)
    local ok, m = pcall(require, name)
    return ok and m or nil
end

local function inKhomeSession()
    return os.getenv("KHOME") == "1"
end

local ONLY_ON_KINDLE = _("This works on a Kindle running khome.")

-- ----------------------------------------------------------------------------
-- Wi-Fi

function Settings.wifiPage(shell)
    local NetworkMgr = require("ui/network/manager")
    return Kit.Page:new{
        title = _("Wi-Fi"),
        rows = function(page)
            local rows = {}
            if not Device:hasWifiToggle() then
                table.insert(rows, Kit.textRow(_("This device's Wi-Fi is looked after by its own system settings.")))
                return rows
            end
            table.insert(rows, Quick.wifiRow(shell))
            local ok_on, on = pcall(NetworkMgr.isWifiOn, NetworkMgr)
            local network
            if ok_on and on then
                local ok_nw, nw = pcall(NetworkMgr.getCurrentNetwork, NetworkMgr)
                network = ok_nw and nw and nw.ssid or nil
            end
            table.insert(rows, Kit.row{
                title = _("Network"),
                subtitle = _("The Wi-Fi network this Kindle is using."),
                value = network or _("Not connected"),
            })
            table.insert(rows, Kit.row{
                title = _("Choose a network"),
                subtitle = _("Shows the networks nearby. Tap one to join it; hold one to forget it."),
                chevron = true,
                on_tap = function()
                    local done = function() page:update() shell:updateStatus() end
                    NetworkMgr.wifi_toggle_long_press = true -- always show the list
                    if ok_on and on then
                        NetworkMgr:reconnectOrShowNetworkMenu(done, true)
                    else
                        NetworkMgr:toggleWifiOn(done, true, true)
                    end
                end,
            })
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Display

function Settings.displayPage(shell)
    return Kit.Page:new{
        title = _("Display"),
        rows = function()
            local rows = {}
            if Device:hasFrontlight() then table.insert(rows, Quick.lightRow(shell)) end
            if Device:hasNaturalLight() then table.insert(rows, Quick.warmthRow()) end
            table.insert(rows, Quick.darkRow())
            table.insert(rows, Kit.choiceRow{
                title = _("Size of menus"),
                subtitle = _("How big the text and buttons of khome's own screens are."),
                items = { { _("Small"), 0.85 }, { _("Normal"), 1 }, { _("Large"), 1.2 }, { _("Largest"), 1.5 } },
                value_func = Kit.scale,
                on_choose = function(v) Kit.setScale(v) end,
            })
            table.insert(rows, Kit.choiceRow{
                title = _("Clear the screen fully"),
                subtitle = _("E-ink leaves faint traces. A full clear removes them with a short flash."),
                items = {
                    { _("Every page"), 1 }, { _("Every 6 pages"), 6 }, { _("Every 12 pages"), 12 },
                    { _("Every 24 pages"), 24 }, { _("Never"), 0 },
                },
                value_func = function() return G_reader_settings:readSetting("full_refresh_count") or 6 end,
                on_choose = function(v)
                    G_reader_settings:saveSetting("full_refresh_count", v)
                    UIManager:setRefreshRate(v, v)
                end,
            })
            local FirstRun = require("khomeui_firstrun")
            local zones = {}
            for _i, zone in ipairs(FirstRun.ZONES) do
                table.insert(zones, { T("%1  ·  %2", FirstRun.zoneLabel(zone[1]), zone[2]), zone[1] })
            end
            table.insert(rows, Kit.choiceRow{
                title = _("Time zone"),
                subtitle = _("Choose a city near you."),
                items = zones,
                value_func = function() return G_reader_settings:readSetting("khome_utc_offset") or 0 end,
                on_choose = function(minutes)
                    FirstRun.setZone(minutes)
                    shell:updateStatus()
                end,
            })
            local Time = mod("khome_time")
            if Time and Time.available() then
                table.insert(rows, Kit.toggleRow{
                    title = _("Set the time automatically"),
                    subtitle = _("Gets the right time from the internet whenever Wi-Fi connects."),
                    checked_func = Time.enabled,
                    on_change = function(on)
                        Time.setEnabled(on)
                        if on then Time.maybeSync() end
                    end,
                })
                table.insert(rows, Kit.row{
                    title = _("Set the time now"),
                    subtitle = _("Needs Wi-Fi. Takes a few seconds."),
                    chevron = true,
                    on_tap = function()
                        local busy = Kit.busy(_("Getting the time…"))
                        local started = Time.sync(function(ok)
                            busy:close()
                            shell:updateStatus()
                            if ok then
                                Kit.message(T(_("The time is now %1."), os.date("%H:%M")))
                            else
                                Kit.error(_("The time couldn't be fetched."), _("Check Wi-Fi and try again."))
                            end
                        end)
                        if not started then busy:close() end
                    end,
                })
            else
                table.insert(rows, Kit.textRow(_("On a Kindle running khome, the time is set from the internet whenever Wi-Fi connects.")))
            end
            table.insert(rows, Kit.toggleRow{
                title = _("12-hour clock"),
                subtitle = _("Shows 3:45 PM instead of 15:45."),
                checked_func = function() return G_reader_settings:isTrue("twelve_hour_clock") end,
                on_change = function(on)
                    G_reader_settings:saveSetting("twelve_hour_clock", on)
                    shell:updateStatus()
                end,
            })
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Reading

Settings.BOOK_TEXT_MIN, Settings.BOOK_TEXT_MAX = 12, 44

function Settings.bookTextSize()
    return G_reader_settings:readSetting("copt_font_size")
        or (G_defaults and G_defaults:readSetting("DCREREADER_CONFIG_DEFAULT_FONT_SIZE")) or 22
end

function Settings.setBookTextSize(size)
    size = math.max(Settings.BOOK_TEXT_MIN, math.min(Settings.BOOK_TEXT_MAX, size))
    G_reader_settings:saveSetting("copt_font_size", size)
    return size
end

--- Languages that have dictionaries to download: { { text, open = function() }, ... }.
function Settings.dictionaryLanguages(ui)
    local dictionary = ui and ui.dictionary
    if not (dictionary and dictionary._genDownloadDictionariesMenu) then return {} end
    local ok, items = pcall(dictionary._genDownloadDictionariesMenu, dictionary)
    if not ok or type(items) ~= "table" then return {} end
    local list = {}
    for _i, item in ipairs(items) do
        if type(item.text) == "string" and type(item.callback) == "function" then
            table.insert(list, { text = item.text, open = item.callback })
        end
    end
    return list
end

function Settings.dictionariesPage(shell)
    return Kit.Page:new{
        title = _("Dictionaries"),
        rows = function()
            local rows = {
                Kit.textRow(_("Pick a language to see its dictionaries. Downloading needs Wi-Fi. Once one is installed, hold a word in a book to look it up.")),
            }
            local languages = Settings.dictionaryLanguages(shell.ui)
            for _i, language in ipairs(languages) do
                table.insert(rows, Kit.row{
                    title = language.text, chevron = true,
                    on_tap = function()
                        local NetworkMgr = require("ui/network/manager")
                        if NetworkMgr:isOnline() then language.open() else NetworkMgr:runWhenOnline(language.open) end
                    end,
                })
            end
            if #languages == 0 then
                table.insert(rows, Kit.textRow(_("The list of dictionaries isn't available right now.")))
            end
            return rows
        end,
    }
end

function Settings.readingPage(shell)
    return Kit.Page:new{
        title = _("Reading"),
        rows = function()
            return {
                Kit.stepper{
                    title = _("Text size in books"),
                    subtitle = _("For books you open from now on. Change it in a book any time."),
                    min = Settings.BOOK_TEXT_MIN, max = Settings.BOOK_TEXT_MAX, step = 1,
                    value_func = Settings.bookTextSize,
                    on_change = function(v) Settings.setBookTextSize(v) end,
                },
                Kit.toggleRow{
                    title = _("Open the last book when khome starts"),
                    subtitle = _("Goes straight back to your book instead of the home screen."),
                    checked_func = function() return G_reader_settings:readSetting("start_with") == "last" end,
                    on_change = function(on)
                        G_reader_settings:saveSetting("start_with", on and "last" or "filemanager")
                    end,
                },
                Kit.row{
                    title = _("Dictionaries"),
                    subtitle = _("Download a dictionary, then hold a word in a book to look it up."),
                    chevron = true,
                    on_tap = function() Kit.push(Settings.dictionariesPage(shell)) end,
                },
                Kit.textRow(_("While reading, tap the top of the page for everything else: fonts, margins, line spacing, bookmarks, search and the dictionary.")),
            }
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Sleep screen

function Settings.sleepPage()
    return Kit.Page:new{
        title = _("Sleep screen"),
        rows = function()
            return {
                Kit.choiceRow{
                    title = _("While the Kindle sleeps, show"),
                    subtitle = _("What stays on the screen when the Kindle is asleep."),
                    items = {
                        { _("The cover of your book"), "cover" },
                        { _("Your reading progress"), "bookstatus" },
                        { _("The page you were on"), "disable" },
                    },
                    value_func = function() return G_reader_settings:readSetting("screensaver_type") or "disable" end,
                    on_choose = function(v) G_reader_settings:saveSetting("screensaver_type", v) end,
                },
                Kit.toggleRow{
                    title = _("Fill the screen with the cover"),
                    subtitle = _("Stretches the cover to the edges instead of leaving a border."),
                    checked_func = function() return G_reader_settings:isTrue("screensaver_stretch_images") end,
                    on_change = function(on) G_reader_settings:saveSetting("screensaver_stretch_images", on) end,
                },
            }
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Storage

function Settings.storagePage(shell)
    return Kit.Page:new{
        title = _("Storage"),
        rows = function()
            local rows = {}
            local System = mod("khome_system")
            local storage = System and System.storage()
            if storage then
                table.insert(rows, Kit.row{
                    title = _("Free space"),
                    subtitle = _("Room left for books."),
                    value = T(_("%1 of %2"), util.getFriendlySize(storage.free), util.getFriendlySize(storage.total)),
                })
            end
            local ok, Books = pcall(require, "khomeui_books")
            if ok and Books.Library and Books.Library.books then
                table.insert(rows, Kit.row{
                    title = _("Books"),
                    subtitle = _("Books in your library."),
                    value = tostring(#Books.Library.books),
                })
            end
            if ok and Books.Library and (Books.Library.kindle_store or 0) > 0 then
                table.insert(rows, Kit.row{
                    title = _("Books from the Kindle Store"),
                    subtitle = Books.kindleStoreNote(Books.Library.kindle_store),
                    value = tostring(Books.Library.kindle_store),
                    chevron = inKhomeSession(),
                    on_tap = function()
                        if not inKhomeSession() then return end
                        Kit.confirm{
                            text = _("Close khome and show the Kindle's own screen, where those books open?\n\nOpen khome in the Library to come back."),
                            ok_text = _("Close khome"),
                            on_ok = function() shell.ui:handleEvent(Event:new("Exit")) end,
                        }
                    end,
                })
            end
            table.insert(rows, Kit.row{
                title = _("Send books over Wi-Fi"),
                subtitle = _("Scan a code with your phone and pick the books to send."),
                chevron = true,
                on_tap = function() UIManager:broadcastEvent(Event:new("khomeWifiTransfer")) end,
            })
            table.insert(rows, Kit.row{
                title = _("Connect to Calibre"),
                subtitle = _("Send books from the Calibre program on a computer, over Wi-Fi."),
                chevron = true,
                on_tap = function()
                    if shell.ui and shell.ui.calibre then
                        UIManager:broadcastEvent(Event:new("StartWirelessConnection"))
                    else
                        Kit.error(_("The Calibre add-on is turned off."), _("Turn it on under Apps, Add-ons, and restart."))
                    end
                end,
            })
            if Device:canToggleMassStorage() then
                table.insert(rows, Kit.row{
                    title = _("Connect to a computer"),
                    subtitle = _("khome steps aside while the computer uses the Kindle's storage."),
                    chevron = true,
                    on_tap = function() require("ui/elements/mass_storage"):start(true) end,
                })
            else
                table.insert(rows, Kit.textRow(_("To copy books from a computer, plug in the cable. The Kindle shows up on the computer; copy books into its documents folder.")))
            end
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Battery

function Settings.batteryPage()
    return Kit.Page:new{
        title = _("Battery"),
        rows = function()
            local rows = {}
            local System = mod("khome_system")
            table.insert(rows, Kit.row{
                title = _("Battery"),
                subtitle = _("How much charge is left."),
                value = (System and System.battery()) or _("unknown"),
            })
            table.insert(rows, Kit.textRow(_("The screen light and Wi-Fi use the most power. Turning Wi-Fi off when you don't need it makes a charge last much longer.")))
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- About

function Settings.aboutPage()
    return Kit.Page:new{
        title = _("About this Kindle"),
        rows = function()
            local rows = {}
            local System, Version = mod("khome_system"), mod("khome_version")
            if not System then
                table.insert(rows, Kit.textRow(_("Details are not available because the khome add-on is turned off.")))
                return rows
            end
            table.insert(rows, Kit.logoRow{ text = "khome" })
            if Version then table.insert(rows, Kit.textRow(Version.display(), { align = "center" })) end
            for _i, section in ipairs(System.about()) do
                table.insert(rows, Kit.sectionHeader(section.title))
                for _j, row in ipairs(section.rows) do
                    table.insert(rows, Kit.row{ title = row[1], value = row[2] })
                end
            end
            table.insert(rows, Kit.row{
                title = _("Show the welcome again"),
                subtitle = _("The first-start steps and the short tour."),
                chevron = true,
                on_tap = function()
                    Kit.pop()
                    require("khomeui_firstrun").start(require("khomeui_shell"))
                end,
            })
            table.insert(rows, Kit.sectionHeader(_("Thanks")))
            table.insert(rows, Kit.textRow(_("khome is built on KOReader. Jobman is by KindleTweaks. The app manager (KPM) is by the KindleModding community.")))
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Updates

function Settings.updatesPage(shell)
    local info, checking
    local amazon, amazon_by_khome
    return Kit.Page:new{
        title = _("Updates"),
        rows = function(page)
            local rows = {}
            local Updates, Version, System = mod("khome_updates"), mod("khome_version"), mod("khome_system")
            if not (Updates and Version) then
                table.insert(rows, Kit.textRow(_("Updates are not available because the khome add-on is turned off.")))
                return rows
            end
            info = info or Updates.known()
            table.insert(rows, Kit.sectionHeader(_("khome")))
            table.insert(rows, Kit.row{
                title = _("This version"),
                value = Version.pretty(Version.current()),
            })
            local status
            if checking then
                status = _("Checking…")
            elseif info then
                status = info.summary
            else
                status = _("Not checked yet.")
            end
            table.insert(rows, Kit.textRow(status))
            if info and info.state == "update" then
                if info.notes then
                    table.insert(rows, Kit.textRow(_("What's new:") .. "\n" .. info.notes))
                end
                table.insert(rows, Kit.row{
                    title = T(_("Install khome %1"), Version.pretty(info.latest)),
                    subtitle = _("khome closes, updates and starts again. Your books and settings stay."),
                    chevron = true,
                    on_tap = function() Updates.install(shell.ui, info) end,
                })
            end
            table.insert(rows, Kit.row{
                title = _("Check for updates now"),
                subtitle = _("Needs Wi-Fi. khome also checks by itself once a day."),
                chevron = true,
                on_tap = function()
                    if checking then return end
                    checking = true
                    page:update()
                    Updates.check(function(result)
                        checking = false
                        info = result
                        page:update()
                        shell:updateTab("settings")
                    end)
                end,
            })

            table.insert(rows, Kit.sectionHeader(_("Amazon's own updates")))
            if System and System.canManageAmazonUpdates() then
                if amazon == nil then
                    amazon = "asking"
                    System.amazonUpdates(function(state, by_khome)
                        amazon, amazon_by_khome = state, by_khome
                        page:update()
                    end)
                end
                if amazon == "asking" then
                    table.insert(rows, Kit.textRow(_("Checking…")))
                elseif amazon == "unknown" then
                    table.insert(rows, Kit.textRow(_("This Kindle's own updater wasn't found, so there is nothing to block.")))
                else
                    table.insert(rows, Kit.toggleRow{
                        title = _("Block Amazon's software updates"),
                        subtitle = _("An Amazon update can remove khome and the jailbreak. Blocking keeps them."),
                        checked_func = function() return amazon == "blocked" end,
                        on_change = function(block)
                            local busy = Kit.busy(_("One moment…"))
                            System.setAmazonUpdates(block, function(ok, message)
                                busy:close()
                                if ok then
                                    amazon = block and "blocked" or "allowed"
                                else
                                    Kit.error(message ~= "" and message or _("That didn't work."), _("Try again, or use Jobman."))
                                end
                                page:update()
                            end)
                        end,
                    })
                    if amazon == "blocked" and not amazon_by_khome then
                        table.insert(rows, Kit.textRow(_("They were blocked by another tool (such as Jobman), not by khome.")))
                    end
                end
            else
                table.insert(rows, Kit.textRow(_("On a Kindle running khome, Amazon's own software updates can be blocked here so they don't remove khome.")))
            end
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Backup and restore

function Settings.backupPage()
    return Kit.Page:new{
        title = _("Backup and restore"),
        rows = function(page)
            local rows = {}
            local System = mod("khome_system")
            if not System then
                table.insert(rows, Kit.textRow(_("Backups are not available because the khome add-on is turned off.")))
                return rows
            end
            table.insert(rows, Kit.textRow(_("A backup holds your settings and reading history. Your books are not in it: they are files you can copy to a computer yourself.")))
            table.insert(rows, Kit.row{
                title = _("Back up now"),
                subtitle = _("Saves a backup in the khome-backups folder on this Kindle."),
                chevron = true,
                on_tap = function()
                    local busy = Kit.busy(_("Saving a backup…"))
                    System.backup(function(path, err)
                        busy:close()
                        if path then
                            Kit.message(_("Backup saved. To keep it safe, copy the khome-backups folder to a computer."))
                        else
                            Kit.error(err, _("Then try again."))
                        end
                        page:update()
                    end)
                end,
            })
            local backups = System.backups()
            if #backups > 0 then
                table.insert(rows, Kit.sectionHeader(_("Put a backup back")))
            end
            for _i, backup in ipairs(backups) do
                table.insert(rows, Kit.row{
                    title = os.date("%Y-%m-%d %H:%M", backup.time),
                    subtitle = _("Replaces your current settings with this backup."),
                    value = util.getFriendlySize(backup.size),
                    chevron = true,
                    on_tap = function()
                        Kit.confirm{
                            text = _("Put this backup back?\n\nYour current settings are replaced, and khome restarts."),
                            ok_text = _("Put it back"),
                            on_ok = function()
                                local busy = Kit.busy(_("Putting the backup back…"))
                                System.restore(backup.path, function(ok, err)
                                    busy:close()
                                    if ok then
                                        -- Don't let the running settings overwrite what was just restored.
                                        UIManager:restartKOReader()
                                    else
                                        Kit.error(err, _("Choose another backup."))
                                    end
                                end)
                            end,
                        }
                    end,
                })
            end
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Apps and tools

function Settings.logPage()
    return Kit.Page:new{
        title = _("Activity log"),
        rows = function()
            local System = mod("khome_system")
            local text = System and System.logLines(60) or ""
            if text == "" then text = _("Nothing has been written to the log yet.") end
            return { Kit.textRow(text) }
        end,
    }
end

function Settings.toolsPage(shell)
    return Kit.Page:new{
        title = _("Apps and tools"),
        rows = function(page)
            local rows = {}
            local System = mod("khome_system")
            table.insert(rows, Kit.row{
                title = _("Terminal"),
                subtitle = _("A command line, for people who want one."),
                chevron = true,
                on_tap = function() require("khomeui_apps").openTerminal(shell) end,
            })
            table.insert(rows, Kit.row{
                title = _("Jobman"),
                subtitle = _("Remote access (SSH), battery health and more. By KindleTweaks."),
                chevron = true,
                on_tap = function() require("khomeui_apps").openJobman(shell) end,
            })
            table.insert(rows, Kit.row{
                title = _("Add-ons"),
                subtitle = _("Turn extra features on or off."),
                chevron = true,
                on_tap = function() Kit.push(require("khomeui_apps").addonsPage()) end,
            })
            if System and System.startsAtBoot() ~= "not_installed" then
                table.insert(rows, Kit.toggleRow{
                    title = _("Start khome when the Kindle starts"),
                    subtitle = _("Off: the Kindle starts the normal way, and khome opens from its Library."),
                    checked_func = function() return System.startsAtBoot() == "on" end,
                    on_change = function(on) System.setStartsAtBoot(on) end,
                })
            end
            table.insert(rows, Kit.row{
                title = _("Open Recovery"),
                subtitle = _("A simple menu for fixing problems: safe start, computer connection, uninstall."),
                chevron = true,
                on_tap = function()
                    if not (System and inKhomeSession()) then
                        Kit.message(ONLY_ON_KINDLE)
                        return
                    end
                    Kit.confirm{
                        text = _("Close khome and open Recovery?"),
                        ok_text = _("Open Recovery"),
                        on_ok = function()
                            local ok, why = System.openRecovery()
                            if not ok then Kit.message(why) end
                        end,
                    }
                end,
            })
            table.insert(rows, Kit.row{
                title = _("Activity log"),
                subtitle = _("What khome did when it last started, for finding problems."),
                chevron = true,
                on_tap = function() Kit.push(Settings.logPage()) end,
            })
            table.insert(rows, Kit.row{
                title = _("KOReader's file browser and menus"),
                subtitle = _("The reading engine's own screens, with every one of its settings. Home brings you back."),
                chevron = true,
                on_tap = function()
                    Kit.pop()
                    shell:showStockFileBrowser()
                end,
            })
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- Restart and power

function Settings.powerPage(shell)
    return Kit.Page:new{
        title = _("Restart and power"),
        rows = function()
            local rows = {}
            if Device:canSuspend() then
                table.insert(rows, Kit.row{
                    title = _("Sleep now"), subtitle = _("The same as pressing the power button."), chevron = true,
                    on_tap = function()
                        UIManager:nextTick(function() UIManager:broadcastEvent(Event:new("RequestSuspend")) end)
                    end,
                })
            end
            table.insert(rows, Kit.row{
                title = _("Restart khome"), subtitle = _("Closes khome and starts it again. Quick."), chevron = true,
                on_tap = function() UIManager:restartKOReader() end,
            })
            if Device:canReboot() then
                table.insert(rows, Kit.row{
                    title = _("Restart the Kindle"), subtitle = _("Turns the Kindle off and on again."), chevron = true,
                    on_tap = function() UIManager:askForReboot() end,
                })
            end
            if Device:canPowerOff() then
                table.insert(rows, Kit.row{
                    title = _("Power off"), subtitle = _("Turns the Kindle off completely."), chevron = true,
                    on_tap = function() UIManager:askForPowerOff() end,
                })
            end
            if inKhomeSession() then
                table.insert(rows, Kit.row{
                    title = _("Show the Kindle's own screen"),
                    subtitle = _("Leaves khome until the next restart. Open khome in the Library to return."),
                    chevron = true,
                    on_tap = function()
                        Kit.confirm{
                            text = _("Close khome and show the Kindle's own screen?"),
                            ok_text = _("Close khome"),
                            on_ok = function() shell.ui:handleEvent(Event:new("Exit")) end,
                        }
                    end,
                })
            end
            return rows
        end,
    }
end

-- ----------------------------------------------------------------------------
-- The tab

--- The sections, in order: { id, title, subtitle, page = function(shell) }.
function Settings.sections()
    local Updates = mod("khome_updates")
    local update_ready = Updates and Updates.available()
    return {
        { id = "wifi", title = _("Wi-Fi"), subtitle = _("Join a network, or turn Wi-Fi off to save power."), page = Settings.wifiPage },
        { id = "display", title = _("Display"), subtitle = _("Light, warmth, dark mode and the size of menus."), page = Settings.displayPage },
        { id = "reading", title = _("Reading"), subtitle = _("Text size in books, and where khome starts."), page = Settings.readingPage },
        { id = "sleep", title = _("Sleep screen"), subtitle = _("What shows while the Kindle is asleep."), page = Settings.sleepPage },
        { id = "storage", title = _("Storage"), subtitle = _("Free space, and getting books onto the Kindle."), page = Settings.storagePage },
        { id = "battery", title = _("Battery"), subtitle = _("Charge left, and how to make it last."), page = Settings.batteryPage },
        { id = "about", title = _("About this Kindle"), subtitle = _("Model, serial number and versions."), page = Settings.aboutPage },
        { id = "updates", title = _("Updates"), subtitle = update_ready and _("A new version of khome is ready.") or _("Keep khome up to date."),
          value = update_ready and _("New") or nil, page = Settings.updatesPage },
        { id = "backup", title = _("Backup and restore"), subtitle = _("Save your settings, or put them back."), page = Settings.backupPage },
        { id = "tools", title = _("Apps and tools"), subtitle = _("Terminal, Jobman, add-ons, Recovery and the log."), page = Settings.toolsPage },
        { id = "power", title = _("Restart and power"), subtitle = _("Sleep, restart or power off."), page = Settings.powerPage },
    }
end

function Settings.build(shell, width, height)
    local rows = {}
    for _i, section in ipairs(Settings.sections()) do
        table.insert(rows, Kit.row{
            title = section.title,
            subtitle = section.subtitle,
            value = section.value,
            chevron = true,
            on_tap = function() Kit.push(section.page(shell)) end,
        })
    end
    return Kit.List:new{ width = width, height = height, rows = rows }
end

Shell:registerTab{
    id = "settings",
    title = _("Settings"),
    icon = "settings",
    order = 50,
    build = Settings.build,
}

return Settings
