describe("khome interface logic", function()
    local Kit, FirstRun, Settings, Apps, Store

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomeui.koplugin/?.lua;plugins/khome.koplugin/?.lua;" .. package.path
        Kit = require("khomekit")
        FirstRun = require("khomeui_firstrun")
        Settings = require("khomeui_settings")
        Apps = require("khomeui_apps")
        Store = require("khomeui_store")
    end)

    describe("sizes", function()
        it("never makes a touch target smaller than 9 mm, on any screen", function()
            for _, dpi in ipairs({ 167, 212, 265, 300 }) do
                local nine_mm = 9 / 25.4 * dpi
                assert.is_true(Kit.touch_size(dpi) >= math.floor(nine_mm), "at " .. dpi .. " dpi")
            end
        end)

        it("keeps the size of menus within its limits", function()
            assert.are.equal(0.85, Kit.clampScale(0.1))
            assert.are.equal(1.5, Kit.clampScale(9))
            assert.are.equal(1.2, Kit.clampScale(1.2))
            assert.are.equal(1, Kit.clampScale("nonsense"))
        end)
    end)

    describe("logo", function()
        it("is a drawing made of paths only, since the renderer draws no text", function()
            local f = assert(io.open(Kit.LOGO, "r"))
            local svg = f:read("*a")
            f:close()
            assert.truthy(svg:find("<path", 1, true))
            assert.is_nil(svg:find("<text", 1, true))
        end)

        it("comes at the size asked for, about 18 mm by default", function()
            assert.are.same({ w = 120, h = 120 }, { w = Kit.logo(120):getSize().w, h = Kit.logo(120):getSize().h })
            assert.are.equal(Kit.mm(18), Kit.logo():getSize().w)
        end)
    end)

    describe("time zone", function()
        it("writes offsets the way the system expects them (sign flipped)", function()
            assert.are.equal("UTC0", FirstRun.posixZone(0))
            assert.are.equal("<+0100>-1", FirstRun.posixZone(60))
            assert.are.equal("<-0500>+5", FirstRun.posixZone(-300))
            assert.are.equal("<+0530>-5:30", FirstRun.posixZone(330))
            assert.are.equal("<-0330>+3:30", FirstRun.posixZone(-210))
            assert.are.equal("<+0545>-5:45", FirstRun.posixZone(345))
            assert.are.equal("UTC0", FirstRun.posixZone(nil))
        end)

        it("labels them for people", function()
            assert.are.equal("UTC", FirstRun.zoneLabel(0))
            assert.are.equal("UTC+5:30", FirstRun.zoneLabel(330))
            assert.are.equal("UTC-8", FirstRun.zoneLabel(-480))
        end)

        it("offers every zone once, west to east", function()
            local last = -10000
            for _, zone in ipairs(FirstRun.ZONES) do
                assert.is_true(zone[1] > last)
                assert.is_string(zone[2])
                last = zone[1]
            end
        end)

        it("moves the clock when applied", function()
            local before = os.getenv("TZ")
            assert.are.equal("<+0530>-5:30", FirstRun.applyZone(330))
            local utc, here = os.date("!*t"), os.date("*t")
            assert.are.equal(330, ((here.hour * 60 + here.min) - (utc.hour * 60 + utc.min)) % 1440)
            assert.is_nil(FirstRun.applyZone("soon"))
            FirstRun.applyZone(0)
            if before then require("ffi").C.setenv("TZ", before, 1) end
        end)
    end)

    describe("first start", function()
        local function env(values) return function(name) return values[name] end end

        it("starts by itself only on a Kindle running khome, and only once", function()
            G_reader_settings:delSetting("khome_first_run_done")
            assert.is_true(FirstRun.due(env{ KHOME = "1" }))
            assert.is_true(FirstRun.due(env{ KHOME_FIRST_RUN = "1" }))
            assert.is_false(FirstRun.due(env{}))
            G_reader_settings:saveSetting("khome_first_run_done", true)
            assert.is_false(FirstRun.due(env{ KHOME = "1" }))
            G_reader_settings:delSetting("khome_first_run_done")
        end)

        it("has the steps the brief asks for, ending in a three-screen tour", function()
            assert.are.same({ "language", "wifi", "timezone", "textsize", "tour1", "tour2", "tour3" }, FirstRun.STEPS)
        end)

        it("lists languages by name", function()
            local languages = FirstRun.languages()
            assert.is_true(#languages > 20)
            for i = 2, #languages do
                assert.is_true(languages[i - 1][1]:lower() <= languages[i][1]:lower())
            end
        end)
    end)

    describe("settings", function()
        it("has every section the brief lists, each with a one-line explanation", function()
            local ids = {}
            for _, section in ipairs(Settings.sections()) do
                table.insert(ids, section.id)
                assert.is_string(section.title)
                assert.is_true(#section.subtitle > 10, section.id .. " needs an explanation")
                assert.is_function(section.page)
            end
            assert.are.same({ "wifi", "display", "reading", "sleep", "storage", "battery", "about",
                "updates", "backup", "tools", "power" }, ids)
        end)

        it("keeps the text size in books within sensible limits", function()
            assert.are.equal(Settings.BOOK_TEXT_MIN, Settings.setBookTextSize(1))
            assert.are.equal(Settings.BOOK_TEXT_MAX, Settings.setBookTextSize(500))
            assert.are.equal(24, Settings.setBookTextSize(24))
            assert.are.equal(24, Settings.bookTextSize())
            G_reader_settings:delSetting("copt_font_size")
        end)
    end)

    describe("apps", function()
        it("describes an app's state in a word or two", function()
            assert.are.equal("Part of khome", Apps.packageState({ protected = true, installed = "1.0.0", upgradable = true }))
            assert.are.equal("Update ready", Apps.packageState({ installed = "1.0.0", upgradable = true }))
            assert.are.equal("Installed", Apps.packageState({ installed = "1.0.0" }))
            assert.are.equal("Not installed", Apps.packageState({}))
        end)

        it("turns add-ons off and on for the next start, without losing other choices", function()
            G_reader_settings:saveSetting("plugins_disabled", { other = true })
            Apps.setAddon("hello", false)
            assert.are.same({ other = true, hello = true }, G_reader_settings:readSetting("plugins_disabled"))
            Apps.setAddon("hello", true)
            assert.are.same({ other = true }, G_reader_settings:readSetting("plugins_disabled"))
            G_reader_settings:delSetting("plugins_disabled")
        end)

        it("says Jobman is unavailable off a Kindle instead of failing", function()
            local state = Apps.jobmanState()
            assert.is_true(state == "unavailable" or state == "missing")
        end)
    end)

    describe("store", function()
        it("is empty, not broken, when the store add-on is off", function()
            assert.are.same({}, Store.catalogs(nil))
            assert.are.same({}, Store.catalogs({ ui = {} }))
        end)

        it("lists what the store add-on offers", function()
            local shell = { ui = { khomestore = { store = { opdsCatalogs = function()
                return { { id = "a", title = "A library", description = "Free books.", url = "https://a.example/opds" } }
            end } } } }
            assert.are.equal("A library", Store.catalogs(shell)[1].title)
        end)

        it("adds the sign-in note to a library's description", function()
            assert.are.equal("Free classics. May ask you to sign in.",
                Store.describe({ description = "Free classics.", needs_login = true, login_note = "May ask you to sign in." }))
            assert.are.equal("Free classics.", Store.describe({ description = "Free classics." }))
        end)
    end)
end)
