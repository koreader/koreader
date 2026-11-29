--[[
The first start: language, Wi-Fi, time zone, text size, then a three-screen tour.
Meant to take under two minutes; every step can be skipped with Next.

It runs once, on a Kindle running khome (or anywhere with KHOME_FIRST_RUN=1, for
trying it out), and again on request from Settings.

Time zone: with the Kindle's own interface gone there is nobody to tell the system
what the local time is, so khome keeps the choice itself (`khome_utc_offset`, in
minutes east of UTC) and applies it to this program at every start.
--]]

local Device = require("device")
local ffi = require("ffi")
local T = require("ffi/util").template
local _ = require("gettext")

local Kit = require("khomekit")
local Quick = require("khomeui_quick")

local FirstRun = {}

FirstRun.STEPS = { "language", "wifi", "timezone", "textsize", "tour1", "tour2", "tour3" }

-- ----------------------------------------------------------------------------
-- Time zone

--- The POSIX TZ value for an offset in minutes east of UTC: 330 -> "<+0530>-5:30".
-- (POSIX counts the other way round, hence the flipped sign.)
function FirstRun.posixZone(minutes)
    minutes = math.floor(tonumber(minutes) or 0)
    if minutes == 0 then return "UTC0" end
    local east = minutes > 0
    local abs = math.abs(minutes)
    local h, m = math.floor(abs / 60), abs % 60
    local name = string.format("<%s%02d%02d>", east and "+" or "-", h, m)
    local offset = string.format("%s%d", east and "-" or "+", h)
    if m ~= 0 then offset = offset .. string.format(":%02d", m) end
    return name .. offset
end

--- "UTC+5:30", "UTC−8", "UTC"
function FirstRun.zoneLabel(minutes)
    if minutes == 0 then return "UTC" end
    local abs = math.abs(minutes)
    local h, m = math.floor(abs / 60), abs % 60
    local text = string.format("UTC%s%d", minutes > 0 and "+" or "-", h)
    if m ~= 0 then text = text .. string.format(":%02d", m) end
    return text
end

--- Every offset in use around the world, west to east, with a few places for each.
FirstRun.ZONES = {
    { -600, "Honolulu" }, { -540, "Anchorage" }, { -480, "Los Angeles, Vancouver" },
    { -420, "Denver, Phoenix" }, { -360, "Chicago, Mexico City" }, { -300, "New York, Toronto, Lima" },
    { -240, "Halifax, Santiago, Caracas" }, { -210, "St. John's" }, { -180, "São Paulo, Buenos Aires" },
    { -60, "Azores" }, { 0, "London, Lisbon, Accra" }, { 60, "Paris, Berlin, Lagos" },
    { 120, "Athens, Cairo, Johannesburg" }, { 180, "Istanbul, Moscow, Nairobi" }, { 210, "Tehran" },
    { 240, "Dubai, Baku" }, { 270, "Kabul" }, { 300, "Karachi, Tashkent" }, { 330, "Delhi, Colombo" },
    { 345, "Kathmandu" }, { 360, "Dhaka, Almaty" }, { 420, "Bangkok, Jakarta, Hanoi" },
    { 480, "Beijing, Singapore, Perth" }, { 540, "Tokyo, Seoul" }, { 570, "Adelaide" },
    { 600, "Sydney, Brisbane" }, { 660, "Nouméa" }, { 720, "Auckland, Fiji" },
}

--- Applies a saved time zone to this program. Returns the TZ value set, or nil.
function FirstRun.applyZone(minutes)
    if minutes == nil then minutes = G_reader_settings:readSetting("khome_utc_offset") end
    if type(minutes) ~= "number" then return nil end
    local tz = FirstRun.posixZone(minutes)
    pcall(ffi.cdef, "int setenv(const char *name, const char *value, int overwrite); void tzset(void);")
    local ok = pcall(function()
        ffi.C.setenv("TZ", tz, 1)
        ffi.C.tzset()
    end)
    return ok and tz or nil
end

function FirstRun.setZone(minutes)
    G_reader_settings:saveSetting("khome_utc_offset", minutes)
    return FirstRun.applyZone(minutes)
end

-- ----------------------------------------------------------------------------
-- Language

--- { { name, code }, ... } sorted by name, for the languages KOReader has.
function FirstRun.languages()
    local Language = require("ui/language")
    local list = {}
    for code, name in pairs(Language.language_names or {}) do
        table.insert(list, { name, code })
    end
    table.sort(list, function(a, b) return a[1]:lower() < b[1]:lower() end)
    return list
end

function FirstRun.setLanguage(code)
    G_reader_settings:saveSetting("language", code)
    pcall(function() _.changeLang(code) end)
end

-- ----------------------------------------------------------------------------
-- The steps

local function footer(wizard, index)
    return function(_page, width)
        local last = index == #FirstRun.STEPS
        return Kit.buttonRow{
            width = width,
            { text = _("Back"), enabled = index > 1, on_tap = function() Kit.pop() end },
            {
                text = last and _("Start reading") or _("Next"), primary = true,
                on_tap = function()
                    if last then wizard:finish() else wizard:show(index + 1) end
                end,
            },
        }
    end
end

local function stepTitle(index, text)
    return T(_("%1 (%2 of %3)"), text, index, #FirstRun.STEPS)
end

local builders = {}

function builders.language(wizard, index)
    return Kit.Page:new{
        title = stepTitle(index, _("Welcome to khome")),
        footer = footer(wizard, index),
        rows = function(page)
            return {
                Kit.logoRow{ text = "khome" },
                Kit.textRow(_("Let's set up a few things. It takes about a minute, and you can change all of it later in Settings.")),
                Kit.choiceRow{
                    title = _("Language"),
                    subtitle = _("The language of menus. Some screens stay in English for now."),
                    items = FirstRun.languages(),
                    value_func = function() return G_reader_settings:readSetting("language") or "en" end,
                    on_choose = function(code)
                        FirstRun.setLanguage(code)
                        page:update()
                    end,
                },
            }
        end,
    }
end

function builders.wifi(wizard, index)
    return Kit.Page:new{
        title = stepTitle(index, _("Wi-Fi")),
        footer = footer(wizard, index),
        rows = function(page)
            local rows = {
                Kit.textRow(_("Wi-Fi is for getting books and updates. Reading works without it.")),
            }
            if Device:hasWifiToggle() then
                local NetworkMgr = require("ui/network/manager")
                table.insert(rows, Quick.wifiRow(wizard.shell))
                table.insert(rows, Kit.row{
                    title = _("Choose a network"),
                    subtitle = _("Shows the networks nearby. Tap yours and type its password."),
                    chevron = true,
                    on_tap = function()
                        local done = function() page:update() wizard.shell:updateStatus() end
                        NetworkMgr.wifi_toggle_long_press = true
                        local ok, on = pcall(NetworkMgr.isWifiOn, NetworkMgr)
                        if ok and on then
                            NetworkMgr:reconnectOrShowNetworkMenu(done, true)
                        else
                            NetworkMgr:toggleWifiOn(done, true, true)
                        end
                    end,
                })
            else
                table.insert(rows, Kit.textRow(_("This device's Wi-Fi is set up in its own system settings.")))
            end
            return rows
        end,
    }
end

function builders.timezone(wizard, index)
    local items = {}
    for _i, zone in ipairs(FirstRun.ZONES) do
        table.insert(items, { T("%1  ·  %2", FirstRun.zoneLabel(zone[1]), zone[2]), zone[1] })
    end
    return Kit.Page:new{
        title = stepTitle(index, _("Time zone")),
        footer = footer(wizard, index),
        rows = function(page)
            return {
                Kit.textRow(_("Pick where you are, so the clock is right.")),
                Kit.choiceRow{
                    title = _("Time zone"),
                    subtitle = _("Choose a city near you."),
                    items = items,
                    value_func = function() return G_reader_settings:readSetting("khome_utc_offset") or 0 end,
                    on_choose = function(minutes)
                        FirstRun.setZone(minutes)
                        wizard.shell:updateStatus()
                        page:update()
                    end,
                },
                Kit.row{ title = _("The time now"), value = function() return os.date("%H:%M") end },
            }
        end,
    }
end

function builders.textsize(wizard, index)
    local Settings = require("khomeui_settings")
    return Kit.Page:new{
        title = stepTitle(index, _("Text size")),
        footer = footer(wizard, index),
        rows = function()
            return {
                Kit.textRow(_("How big should the words in your books be? You can change this in any book.")),
                Kit.stepper{
                    title = _("Text size in books"),
                    subtitle = _("Bigger numbers are bigger words."),
                    min = Settings.BOOK_TEXT_MIN, max = Settings.BOOK_TEXT_MAX, step = 1,
                    value_func = Settings.bookTextSize,
                    on_change = function(v) Settings.setBookTextSize(v) end,
                },
                Kit.choiceRow{
                    title = _("Size of menus"),
                    subtitle = _("How big khome's own text and buttons are."),
                    items = { { _("Small"), 0.85 }, { _("Normal"), 1 }, { _("Large"), 1.2 }, { _("Largest"), 1.5 } },
                    value_func = Kit.scale,
                    on_choose = function(v) Kit.setScale(v) end,
                },
            }
        end,
    }
end

local TOUR = {
    tour1 = {
        title = _("Finding your way"),
        lines = {
            _("The bar at the bottom is always there: Home, Library, Store, Apps and Settings."),
            _("Home shows the book you are reading and what you opened lately. Library has every book, as covers or a list."),
            _("In a book, tap the right side to turn the page and the left side to go back. Tap the top for the book's menu."),
        },
    },
    tour2 = {
        title = _("Getting books"),
        lines = {
            _("Store has free libraries of books you can keep."),
            _("To send your own books from a phone, open Send books over Wi-Fi and scan the code."),
            _("Or plug the Kindle into a computer and copy books into its documents folder."),
        },
    },
    tour3 = {
        title = _("If something goes wrong"),
        lines = {
            _("Tap the bar at the top for light, Wi-Fi and sleep."),
            _("If khome ever stops working, press the power button five times quickly. A simple menu called Recovery opens and can fix or remove khome."),
            _("That's all. Enjoy your books."),
        },
    },
}

for id, tour in pairs(TOUR) do
    builders[id] = function(wizard, index)
        return Kit.Page:new{
            title = stepTitle(index, tour.title),
            footer = footer(wizard, index),
            rows = function()
                local rows = {}
                for _i, line in ipairs(tour.lines) do table.insert(rows, Kit.textRow(line)) end
                return rows
            end,
        }
    end
end

-- ----------------------------------------------------------------------------

--- True when the welcome should start by itself.
function FirstRun.due(getenv)
    getenv = getenv or os.getenv
    if G_reader_settings:isTrue("khome_first_run_done") then return false end
    return getenv("KHOME") == "1" or getenv("KHOME_FIRST_RUN") == "1"
end

local Wizard = {}
Wizard.__index = Wizard

function Wizard:show(index)
    local id = FirstRun.STEPS[index]
    if not id then return self:finish() end
    self.depth = index
    Kit.push(builders[id](self, index))
end

function Wizard:finish()
    G_reader_settings:saveSetting("khome_first_run_done", true)
    G_reader_settings:flush()
    for _i = 1, #FirstRun.STEPS do
        if not Kit.pop() then break end
    end
    FirstRun.active = nil
    self.shell:showTab("home")
end

--- Starts the welcome (again). `shell` is the khome shell.
function FirstRun.start(shell)
    local wizard = setmetatable({ shell = shell }, Wizard)
    FirstRun.active = wizard
    wizard:show(1)
    return wizard
end

--- Starts it if this is the first time.
function FirstRun.maybeStart(shell)
    if FirstRun.active or not FirstRun.due() then return false end
    FirstRun.start(shell)
    return true
end

return FirstRun
