describe("khome system", function()
    local System, UIManager, DataStorage, lfs

    setup(function()
        require("commonrequire")
        package.path = "plugins/khome.koplugin/?.lua;" .. package.path
        System = require("khome_system")
        UIManager = require("ui/uimanager")
        DataStorage = require("datastorage")
        lfs = require("libs/libkoreader-lfs")
    end)

    -- Background jobs report back through scheduled polls: run them until `done()`.
    local function waitFor(done)
        local ffiutil = require("ffi/util")
        for _ = 1, 100 do
            if done() then return true end
            ffiutil.usleep(100000)
            for _ = 1, 20 do
                UIManager:_checkTasks()
            end
        end
        return done()
    end

    it("writes model names the way people do", function()
        assert.are.equal("Kindle Paperwhite 5", System.prettyModel("KindlePaperWhite5"))
        assert.are.equal("Kindle Colorsoft", System.prettyModel("KindleColorSoft"))
        assert.are.equal("Kindle Scribe", System.prettyModel("KindleScribe"))
        assert.is_nil(System.prettyModel(nil))
    end)

    it("describes the device in sections, off a Kindle too", function()
        local sections = System.about()
        assert.is_true(#sections >= 3)
        local labels = {}
        for _, section in ipairs(sections) do
            assert.is_string(section.title)
            for _, row in ipairs(section.rows) do
                assert.is_string(row[1])
                assert.is_string(row[2])
                labels[row[1]] = row[2]
            end
        end
        assert.is_string(labels["khome version"])
        assert.truthy(labels["Reading engine"]:find("KOReader", 1, true))
        assert.are.equal("not installed", labels["khome at boot"])
        assert.are.equal("no", labels["Running in place of the Kindle UI"])
    end)

    it("answers politely when there is nothing to manage", function()
        assert.are.equal("not_installed", System.startsAtBoot())
        assert.is_false(System.setStartsAtBoot(false))
        local state, by_khome
        System.amazonUpdates(function(s, b) state, by_khome = s, b end)
        assert.are.equal("unknown", state)
        assert.is_false(by_khome)
        local ok, message
        System.setAmazonUpdates(true, function(o, m) ok, message = o, m end)
        assert.is_false(ok)
        assert.is_string(message)
        local opened, why = System.openRecovery()
        assert.is_false(opened)
        assert.is_string(why)
        assert.are.equal("", System.logLines(10))
    end)

    it("only accepts archives that hold khome's settings and nothing else", function()
        assert.is_true(System.backupLooksSafe("settings.reader.lua\nsettings/\nsettings/opds.lua\nhistory.lua\n"))
        assert.is_false(System.backupLooksSafe(""))
        assert.is_false(System.backupLooksSafe("settings.reader.lua\n/etc/passwd\n"))
        assert.is_false(System.backupLooksSafe("settings/../../etc/passwd\n"))
        assert.is_false(System.backupLooksSafe("reader.lua\n"))
        assert.is_false(System.backupLooksSafe("settings.reader.lua.evil\n"))
    end)

    it("backs settings up and puts them back", function()
        local data_dir = DataStorage:getDataDir()
        local marker = data_dir .. "/settings/khome-spec-marker.lua"
        lfs.mkdir(data_dir .. "/settings")
        local f = io.open(marker, "w")
        f:write("return { kept = true }\n")
        f:close()
        local reader_settings = data_dir .. "/settings.reader.lua"
        local made_settings = false
        if not lfs.attributes(reader_settings, "mode") then
            f = io.open(reader_settings, "w")
            f:write("return {}\n")
            f:close()
            made_settings = true
        end

        local path, err
        local finished = false
        System.backup(function(p, e) path, err, finished = p, e, true end)
        assert.is_true(waitFor(function() return finished end))
        assert.is_nil(err)
        assert.truthy(path:match("khome%-backup%-[%d%-]+%.tar%.gz$"))
        assert.are.equal("file", lfs.attributes(path, "mode"))
        assert.are.equal(path, System.backups()[1].path)

        os.remove(marker)
        local ok
        finished = false
        System.restore(path, function(o) ok, finished = o, true end)
        assert.is_true(waitFor(function() return finished end))
        assert.is_true(ok)
        assert.are.equal("file", lfs.attributes(marker, "mode"))

        -- A file that is not a backup is refused and changes nothing.
        local bogus = System.backupDir() .. "/khome-backup-00000000-000000.tar.gz"
        f = io.open(bogus, "w")
        f:write("not an archive")
        f:close()
        local message
        finished = false
        System.restore(bogus, function(o, m) ok, message, finished = o, m, true end)
        assert.is_true(waitFor(function() return finished end))
        assert.is_false(ok)
        assert.truthy(message:find("isn't a khome backup", 1, true))

        os.remove(bogus)
        os.remove(path)
        os.remove(marker)
        if made_settings then os.remove(reader_settings) end
        lfs.rmdir(System.backupDir())
    end)
end)
