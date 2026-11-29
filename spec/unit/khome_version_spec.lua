describe("khome version and updates", function()
    local Version, Updates

    setup(function()
        require("commonrequire")
        package.path = "plugins/khome.koplugin/?.lua;" .. package.path
        Version = require("khome_version")
        Updates = require("khome_updates")
    end)

    describe("versions", function()
        it("parses releases, later builds and dev builds", function()
            assert.are.same({ 1, 2, 3, 0 }, Version.parse("v1.2.3"))
            assert.are.same({ 1, 2, 3, 0 }, Version.parse("1.2.3"))
            assert.are.same({ 1, 2, 3, 5 }, Version.parse("v1.2.3-5-gabc1234"))
            assert.are.same({ 1, 3, 0, -1 }, Version.parse("v1.3.0-dev-gabc1234"))
            assert.are.same({ 0, 0, 0, 0 }, Version.parse(nil))
            assert.are.same({ 0, 0, 0, 0 }, Version.parse("garbage"))
        end)

        it("orders them like the updater script does", function()
            local ordered = {
                "v0.9.12", "v1.1.9", "v1.2.0-dev-gabc", "v1.2.0", "v1.2.0-45-gabcdef1", "v1.2.1", "v1.10.0", "v2.0.0",
            }
            for i = 1, #ordered do
                for j = 1, #ordered do
                    local expected = i == j and 0 or (i > j and 1 or -1)
                    assert.are.equal(expected, Version.compare(ordered[i], ordered[j]),
                        ordered[i] .. " vs " .. ordered[j])
                end
            end
            assert.are.equal(0, Version.compare("1.2.0", "v1.2.0"))
        end)

        it("tells khome releases from upstream KOReader tags", function()
            assert.is_true(Version.isRelease("v1.2.0"))
            assert.is_true(Version.isRelease("v12.0.3"))
            assert.is_false(Version.isRelease("v2026.07.1"))
            assert.is_false(Version.isRelease("v2026.07"))
            assert.is_false(Version.isRelease("v1.2.0-5-gabc"))
            assert.is_false(Version.isRelease("1.2.0"))
            assert.is_false(Version.isRelease(nil))
        end)

        it("reads the version file and shows it in plain form", function()
            local path = os.tmpname()
            local f = io.open(path, "w")
            f:write("v1.2.0-5-gabc1234\n")
            f:close()
            assert.are.equal("v1.2.0-5-gabc1234", Version.current(path))
            assert.are.equal("1.2.0 (test build)", Version.pretty(Version.current(path)))
            assert.are.equal("1.2.0", Version.pretty("v1.2.0"))
            os.remove(path)
            assert.is_nil(Version.current(path))
            assert.are.equal("unknown", Version.pretty(nil))
        end)

        it("names both khome and the engine", function()
            local text = Version.display()
            assert.truthy(text:find("khome", 1, true))
            assert.truthy(text:find("engine: KOReader", 1, true))
        end)
    end)

    describe("updates", function()
        it("reads the updater's answer", function()
            local info = Updates.parseMachine("flavor=kindlehf\ninstalled=v1.1.0\nengine=v2026.07.1-40-gabc\nlatest=v1.2.0\nstate=update\nnotes=/var/tmp/x.json\n")
            assert.are.equal("kindlehf", info.flavor)
            assert.are.equal("v1.1.0", info.installed)
            assert.are.equal("v1.2.0", info.latest)
            assert.are.equal("update", info.state)
            assert.is_nil(Updates.parseMachine("installed=\nstate=missing\n").installed)
        end)

        it("pulls plain release notes out of GitHub's reply", function()
            local path = os.tmpname()
            local f = io.open(path, "w")
            f:write('{"tag_name":"v1.2.0","body":"- Faster library\\r\\n- Fixes\\r\\n"}')
            f:close()
            assert.are.equal("- Faster library\n- Fixes", Updates.readNotes(path))
            f = io.open(path, "w")
            f:write("not json")
            f:close()
            assert.is_nil(Updates.readNotes(path))
            os.remove(path)
            assert.is_nil(Updates.readNotes(path))
        end)

        it("says where things stand in one sentence", function()
            assert.are.equal("Update to 1.2.0 is ready to install.", Updates.summarise({ state = "update", latest = "v1.2.0" }))
            assert.are.equal("khome is up to date.", Updates.summarise({ state = "uptodate" }))
            assert.truthy(Updates.summarise({ state = "offline" }):find("Wi%-Fi"))
            assert.truthy(Updates.summarise({ state = "foreign" }):find("isn't khome", 1, true))
        end)

        it("answers 'unavailable' off a khome Kindle, without running anything", function()
            local got
            Updates.check(function(info) got = info end)
            assert.are.equal("unavailable", got.state)
            assert.is_false(Updates.backgroundCheck())
            assert.is_false(Updates.available())
        end)

        it("remembers a found update for the badge, and forgets it once installed", function()
            local current = Version.current
            Version.current = function() return "v1.1.0" end
            Updates.remember({ state = "update", installed = "v1.1.0", latest = "v1.2.0", notes = "- New" })
            assert.is_true(Updates.available())
            assert.are.equal("- New", Updates.known().notes)
            -- offline answers never overwrite what is known
            Updates.remember({ state = "offline" })
            assert.is_true(Updates.available())
            -- after the update
            Version.current = function() return "v1.2.0" end
            assert.is_false(Updates.available())
            assert.is_nil(G_reader_settings:readSetting("khome_update_known"))
            -- a known update survives an unrelated reinstall of an older version
            Version.current = function() return "v1.1.0" end
            Updates.remember({ state = "update", installed = "v1.1.0", latest = "v1.2.0" })
            Version.current = function() return "v1.1.1" end
            assert.is_true(Updates.available())
            Version.current = current
            G_reader_settings:delSetting("khome_update_known")
        end)
    end)
end)
