describe("khomestore free catalogs (OPDS presets)", function()
    local DataStorage, LuaSettings, Opds, ffiUtil, util
    local dir, file
    local all_presets

    local function writeServers(servers, extra)
        os.remove(file)
        os.remove(file .. ".old")
        local settings = LuaSettings:open(file)
        if servers then settings:saveSetting("servers", servers) end
        for k, v in pairs(extra or {}) do
            settings:saveSetting(k, v)
        end
        settings:flush()
    end

    local function read()
        return LuaSettings:open(file)
    end

    local function urls(servers)
        local list = {}
        for __, server in ipairs(servers) do
            table.insert(list, server.url)
        end
        return list
    end

    local function count(servers, needle)
        local n = 0
        for __, server in ipairs(servers) do
            if server.url:find(needle, 1, true) then n = n + 1 end
        end
        return n
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomestore.koplugin/?.lua;" .. package.path
        DataStorage = require("datastorage")
        LuaSettings = require("luasettings")
        Opds = require("khomestore_opds")
        ffiUtil = require("ffi/util")
        util = require("util")
        dir = DataStorage:getDataDir() .. "/opds-spec"
        ffiUtil.purgeDir(dir)
        util.makePath(dir)
        file = dir .. "/opds.lua"
        all_presets = Opds.presets
    end)

    -- The scenarios below are written around the two English-language libraries; the
    -- full list has its own test at the end.
    before_each(function()
        Opds.presets = { all_presets[1], all_presets[2] }
    end)

    teardown(function()
        Opds.presets = all_presets
    end)

    describe("presets", function()
        it("include Project Gutenberg and Standard Ebooks", function()
            local by_id = {}
            for __, preset in ipairs(Opds.catalogs()) do
                by_id[preset.id] = preset
                assert.is_string(preset.title)
                assert.is_string(preset.description)
                assert.is_nil(preset.description:find("\n", 1, true))
                assert.is_boolean(preset.needs_login)
            end
            assert.are.equal("https://m.gutenberg.org/ebooks.opds/", by_id.gutenberg.url)
            assert.is_false(by_id.gutenberg.needs_login)
            assert.are.equal("https://standardebooks.org/feeds/opds", by_id.standardebooks.url)
            assert.is_true(by_id.standardebooks.needs_login)
            assert.is_string(by_id.standardebooks.login_note)
        end)

        it("are handed out as copies", function()
            local list = Opds.catalogs()
            list[1].url = "https://changed.example/"
            assert.are.equal("https://m.gutenberg.org/ebooks.opds/", Opds.catalogs()[1].url)
        end)

        it("point at the stock OPDS settings file", function()
            assert.are.equal(DataStorage:getSettingsDir() .. "/opds.lua", Opds.settingsFile())
        end)
    end)

    describe("ensurePresets on the settings file", function()
        it("adds the presets after the reader's own catalogs, which stay untouched", function()
            local mine = {
                { title = "My Calibre", url = "http://192.168.1.10:8080/opds", username = "me", password = "pw", raw_names = true },
                { title = "Somewhere", url = "https://books.example/catalog.atom", sync = true, sync_dir = "/tmp/x" },
            }
            writeServers(util.tableDeepCopy(mine), { downloads = { "kept" }, settings = { filetypes = "epub" } })
            local result = Opds.ensurePresets(nil, { settings_file = file })
            assert.is_false(result.deferred)
            assert.are.same({ "gutenberg", "standardebooks" }, result.added)

            local saved = read()
            local servers = saved:readSetting("servers")
            assert.are.equal(4, #servers)
            assert.are.same(mine[1], servers[1])
            assert.are.same(mine[2], servers[2])
            assert.are.same({ title = "Project Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/" }, servers[3])
            assert.are.same({ title = "Standard Ebooks", url = "https://standardebooks.org/feeds/opds" }, servers[4])
            -- The rest of the file is as it was.
            assert.are.same({ "kept" }, saved:readSetting("downloads"))
            assert.are.same({ filetypes = "epub" }, saved:readSetting("settings"))
        end)

        it("adds nothing the second time", function()
            writeServers({ { title = "Mine", url = "https://books.example/opds" } })
            Opds.ensurePresets(nil, { settings_file = file })
            local once = read():readSetting("servers")
            for __ = 1, 3 do
                local again = Opds.ensurePresets(nil, { settings_file = file })
                assert.are.same({}, again.added)
                assert.is_false(again.deferred)
            end
            local servers = read():readSetting("servers")
            assert.are.same(once, servers)
            assert.are.equal(3, #servers)
            assert.are.equal(1, count(servers, "gutenberg.org"))
            assert.are.equal(1, count(servers, "standardebooks.org"))
        end)

        it("does not duplicate a catalog the reader already has under another spelling", function()
            writeServers({
                { title = "Gutenberg (mine)", url = "https://www.gutenberg.org/ebooks.opds/?format=opds", username = "u" },
                { title = "SE", url = "http://StandardEbooks.org/feeds/opds/" },
            })
            local result = Opds.ensurePresets(nil, { settings_file = file })
            assert.are.same({}, result.added)
            local servers = read():readSetting("servers")
            assert.are.equal(2, #servers)
            assert.are.equal("Gutenberg (mine)", servers[1].title)
            assert.are.equal("u", servers[1].username)
            assert.are.equal("https://www.gutenberg.org/ebooks.opds/?format=opds", servers[1].url)
        end)

        it("does not bring back a preset the reader deleted", function()
            writeServers({ { title = "Mine", url = "https://books.example/opds" } })
            Opds.ensurePresets(nil, { settings_file = file })

            -- The reader deletes Project Gutenberg in the OPDS browser.
            local settings = read()
            local servers = settings:readSetting("servers")
            for i = #servers, 1, -1 do
                if servers[i].url:find("gutenberg", 1, true) then table.remove(servers, i) end
            end
            settings:saveSetting("servers", servers)
            settings:flush()

            local result = Opds.ensurePresets(nil, { settings_file = file })
            assert.are.same({}, result.added)
            servers = read():readSetting("servers")
            assert.are.same({ "https://books.example/opds", "https://standardebooks.org/feeds/opds" }, urls(servers))
        end)

        it("respects a deletion of a catalog the reader had before khome", function()
            writeServers({ { title = "PG", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" } })
            assert.are.same({ "standardebooks" }, Opds.ensurePresets(nil, { settings_file = file }).added)
            local settings = read()
            settings:saveSetting("servers", {})
            settings:flush()
            assert.are.same({}, Opds.ensurePresets(nil, { settings_file = file }).added)
            assert.are.same({}, read():readSetting("servers"))
        end)

        it("waits when the OPDS plugin has not made its list yet", function()
            writeServers(nil)
            local result = Opds.ensurePresets(nil, { settings_file = file })
            assert.is_true(result.deferred)
            assert.are.same({}, result.added)
            local saved = read()
            assert.is_nil(saved:readSetting("servers"))
            assert.is_nil(saved:readSetting("khome_presets"))
        end)

        it("still offers a preset added to khome later", function()
            writeServers({})
            Opds.ensurePresets(nil, { settings_file = file })
            table.insert(Opds.presets, {
                id = "later", title = "Later", description = "Added in an update.",
                url = "https://later.example/opds", needs_login = false,
            })
            local result = Opds.ensurePresets(nil, { settings_file = file })
            table.remove(Opds.presets)
            assert.are.same({ "later" }, result.added)
            assert.are.equal(3, #read():readSetting("servers"))
        end)
    end)

    describe("ensurePresets through the loaded OPDS plugin", function()
        -- A stand-in with the same loading behaviour as plugins/opds.koplugin/main.lua.
        local function fakePlugin(defaults)
            return {
                default_servers = defaults,
                loadSettings = function(self)
                    if self.settings then return end
                    self.settings = LuaSettings:open(file)
                    self.servers = self.settings:readSetting("servers", self.default_servers)
                end,
            }
        end

        it("tops up the plugin's own live list, defaults included, and saves it", function()
            writeServers(nil)
            local plugin = fakePlugin({
                { title = "Project Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" },
                { title = "Other", url = "https://other.example/opds" },
            })
            local result = Opds.ensurePresets({ opds = plugin })
            assert.is_false(result.deferred)
            assert.are.same({ "standardebooks" }, result.added)
            -- The live list the plugin's browser will show:
            assert.are.equal(3, #plugin.servers)
            assert.are.equal(plugin.servers, plugin.settings:readSetting("servers"))
            -- and what is on disk:
            assert.are.same({
                "https://m.gutenberg.org/ebooks.opds/?format=opds",
                "https://other.example/opds",
                "https://standardebooks.org/feeds/opds",
            }, urls(read():readSetting("servers")))

            assert.are.same({}, Opds.ensurePresets({ opds = plugin }).added)
            assert.are.equal(3, #plugin.servers)
        end)

        it("works with the real OPDS plugin's defaults", function()
            -- The stock defaults already carry both catalogs: nothing is duplicated.
            local source = assert(io.open("plugins/opds.koplugin/main.lua", "r"))
            local text = source:read("*a")
            source:close()
            assert.is_truthy(text:find('settings_file = DataStorage:getSettingsDir() .. "/opds.lua"', 1, true))
            assert.is_truthy(text:find('self.settings:readSetting("servers", self.default_servers)', 1, true))
            local defaults = {}
            for url in text:match("default_servers = (%b{})"):gmatch('url = "([^"]+)"') do
                table.insert(defaults, { title = url, url = url })
            end
            assert.is_true(#defaults >= 2)
            writeServers(nil)
            local plugin = fakePlugin(defaults)
            local before = #defaults
            assert.are.same({}, Opds.ensurePresets({ opds = plugin }).added)
            assert.are.equal(before, #plugin.servers)
        end)
    end)

    describe("open", function()
        local function fakeUi(rows)
            local selected = {}
            local plugin = { shown = 0 }
            function plugin:onShowOPDSCatalog()
                self.shown = self.shown + 1
                self.opds_browser = {
                    item_table = rows,
                    onMenuSelect = function(_, item) table.insert(selected, item) end,
                }
            end
            return { opds = plugin }, selected, plugin
        end

        it("opens the reader's own entry for the catalog, with its login", function()
            local rows = {
                { text = "Downloads" },
                { text = "Mine", url = "https://books.example/opds" },
                { text = "SE", url = "https://standardebooks.org/feeds/opds/", username = "me@example.com" },
            }
            local ui, selected, plugin = fakeUi(rows)
            local ok = Opds.open(ui, Opds.catalogs()[2])
            assert.is_true(ok)
            assert.are.equal(1, plugin.shown)
            assert.are.equal(1, #selected)
            assert.are.equal(rows[3], selected[1])
            assert.are.equal(3, selected[1].idx)
        end)

        it("opens the address directly when the reader has no entry for it", function()
            local ui, selected = fakeUi({ { text = "Downloads" } })
            assert.is_true(Opds.open(ui, Opds.catalogs()[1]))
            assert.are.equal("https://m.gutenberg.org/ebooks.opds/", selected[1].url)
            assert.are.equal("Project Gutenberg", selected[1].text)
            assert.is_nil(selected[1].idx)
        end)

        it("says why in one sentence when the OPDS plugin is not there", function()
            for __, ui in ipairs{ {}, { opds = {} } } do
                local ok, err = Opds.open(ui, Opds.catalogs()[1])
                assert.is_false(ok)
                assert.is_string(err)
            end
            local ok, err = Opds.open(nil, Opds.catalogs()[1])
            assert.is_false(ok)
            assert.is_string(err)
            ok, err = Opds.open(fakeUi({}), nil)
            assert.is_false(ok)
            assert.is_string(err)
        end)

        it("matches the entry points of the real OPDS plugin", function()
            -- If upstream renames these, Opds.open needs another look.
            local function source(name)
                local f = assert(io.open("plugins/opds.koplugin/" .. name, "r"))
                local text = f:read("*a")
                f:close()
                return text
            end
            local main = source("main.lua")
            assert.is_truthy(main:find("function OPDS:onShowOPDSCatalog()", 1, true))
            assert.is_truthy(main:find("function OPDS:loadSettings()", 1, true))
            assert.is_truthy(main:find("self.opds_browser = OPDSBrowser:new", 1, true))
            local browser = source("opdsbrowser.lua")
            assert.is_truthy(browser:find("function OPDSBrowser:onMenuSelect(item)", 1, true))
            assert.is_truthy(browser:find("self.root_catalog_username     = item.username", 1, true))
        end)
    end)
    describe("the full list", function()
        it("offers free libraries in several languages, all over https, each explained", function()
            Opds.presets = all_presets
            local ids = {}
            for __, preset in ipairs(Opds.catalogs()) do
                table.insert(ids, preset.id)
                assert.truthy(preset.url:match("^https://"), preset.id .. " must use https")
                assert.is_true(#preset.description > 10, preset.id .. " needs a description")
                assert.is_nil(preset.url:find("ebooks.com", 1, true) and not preset.url:find("standardebooks", 1, true) or nil,
                    "no shop belongs in the free libraries")
            end
            assert.are.same({ "gutenberg", "standardebooks", "wolnelektury", "textos", "ebooksgratuits" }, ids)
        end)

        it("adds every one of them to a reader's catalog list, once", function()
            Opds.presets = all_presets
            writeServers({ { title = "Mine", url = "https://books.example/opds" } })
            assert.are.equal(5, #Opds.ensurePresets(nil, { settings_file = file }).added)
            assert.are.equal(6, #read():readSetting("servers"))
            assert.are.same({}, Opds.ensurePresets(nil, { settings_file = file }).added)
            assert.are.equal(6, #read():readSetting("servers"))
        end)
    end)
    describe("going back from a library opened in the Store", function()
        local OPDSBrowser
        setup(function()
            package.path = "plugins/opds.koplugin/?.lua;" .. package.path
            OPDSBrowser = require("opdsbrowser")
        end)

        it("closes the catalog browser at the library's first page, back to the Store", function()
            local closed, reinit = 0, 0
            local browser = {
                paths = { { url = "https://wolnelektury.pl/opds/" } },
                khome_single_catalog = true,
                close_callback = function() closed = closed + 1 end,
                init = function() reinit = reinit + 1 end,
            }
            assert.is_true(OPDSBrowser.onReturn(browser))
            assert.are.equal(1, closed)
            assert.are.equal(0, reinit)
        end)

        it("leaves the reading engine's own catalog list as it was", function()
            local closed, reinit = 0, 0
            local browser = {
                paths = { { url = "https://books.example/opds" } },
                close_callback = function() closed = closed + 1 end,
                init = function() reinit = reinit + 1 end,
            }
            assert.is_true(OPDSBrowser.onReturn(browser))
            assert.are.equal(0, closed)
            assert.are.equal(1, reinit)
        end)

        it("marks the browser when a library is opened from the Store", function()
            local selected
            local browser = { item_table = { { text = "Downloads" } }, onMenuSelect = function(_, item) selected = item end }
            local plugin = { opds_browser = browser, onShowOPDSCatalog = function() end }
            assert.is_true(Opds.open({ opds = plugin }, all_presets[3]))
            assert.is_true(browser.khome_single_catalog)
            assert.are.equal("https://wolnelektury.pl/opds/", selected.url)
        end)
    end)
end)
