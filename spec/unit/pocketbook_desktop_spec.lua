describe("PocketBook Applications menu", function()
    local Desktop, ffiUtil, lfs, rapidjson, util
    local root, path, backup, staged, focused
    -- Reduced PB710 layout, with a custom app and General deliberately moved.
    local original = [[{
        "version": "8",
        "applications": {"_comment": ["Example: U_koreader"], "U_notes": {"title": "Заметки", "id": 9007199254740993}},
        "view": {"groups": [
            {"title": "@Games", "apps": ["PB_Chess"]},
            {"title": "@General", "sort": "title", "apps": ["PB_Calc", "U_notes"]},
            {"title": "@Services", "sort": "title", "apps": ["PB_Dropbox"]}
        ]}
    }]]

    setup(function()
        require("commonrequire")
        Desktop = require("device/pocketbook/desktop")
        ffiUtil = require("ffi/util")
        lfs = require("libs/libkoreader-lfs")
        rapidjson = require("rapidjson")
        util = require("util")
    end)

    before_each(function()
        root = os.tmpname()
        os.remove(root)
        path = root .. "/system/config/desktop/view.json"
        backup = path .. ".koreader.bak"
        staged = path .. ".koreader.pending"
        focused = root .. "/applications/koreader/pocketbook/koreader_f.bmp"
        assert(util.makePath(root .. "/system/config/desktop"))
        assert(util.makePath(root .. "/applications/koreader/pocketbook"))
        assert(util.writeToFile("launcher", root .. "/applications/koreader.app"))
        assert(util.writeToFile("normal", root .. "/applications/koreader/pocketbook/koreader.bmp"))
        assert(util.writeToFile("focused", focused))
        assert(util.writeToFile(original, path))
    end)

    after_each(function()
        ffiUtil.purgeDir(root)
    end)

    it("retries interrupted or failed setup, then skips the menu for the rest of the revision", function()
        local inkview = package.loaded["ffi/inkview"]
        package.replace("ffi/inkview", { GetDeviceModel = function() return "PB710" end })
        local device = require("device/pocketbook/device")
        package.replace("ffi/inkview", inkview)
        package.unload("device/pocketbook/device")
        device.home_dir = root

        local settings = G_reader_settings
        finally(function() G_reader_settings = settings end)
        local function start(interrupted)
            G_reader_settings = require("luasettings"):open(root .. "/settings.lua")
            local pending
            device:UIManagerReady({ tickAfterNext = function(_, action) pending = action end })
            if pending and not interrupted then pending() end
            return pending
        end
        -- The first process exits after recording the version, before the next UI tick.
        assert.is_function(start(true))
        assert(os.remove(focused))
        assert.is_function(start())
        G_reader_settings:flush()
        assert.are.equal(original, util.readFromFile(path))
        assert(util.writeToFile("focused", focused))
        local fail = stub(ffiUtil, "fsyncOpenedFile", function() return false, "full" end)
        start()
        fail:revert()
        G_reader_settings:flush()
        assert.stub(fail).was_called(1)
        assert.is_false(util.pathExists(backup))
        assert.is_function(start())
        G_reader_settings:flush()
        assert.are.equal(original, util.readFromFile(backup))
        assert.is_nil(start())
    end)

    it("adds the launcher and both icons to General once and saves the original menu", function()
        Desktop.installIcon(root)
        local expected = rapidjson.decode(original)
        expected.applications.U_koreader = {
            title = "KOReader",
            path = root .. "/applications/koreader.app",
            icon = { path = "applications/koreader/pocketbook/koreader.bmp" },
            focused_icon = { path = "applications/koreader/pocketbook/koreader_f.bmp" },
        }
        table.insert(expected.view.groups[2].apps, "U_koreader")
        assert.same(expected, rapidjson.load(path))
        assert.matches("9007199254740993", util.readFromFile(path))
        assert.are.equal(original, util.readFromFile(backup))
        -- Putting the original menu back is a user's choice.
        assert(util.writeToFile(original, path))
        Desktop.installIcon(root)
        assert.are.equal(original, util.readFromFile(path))
    end)

    it("replaces a bare UR_ reference in place instead of adding a duplicate", function()
        local menu = rapidjson.decode(original)
        table.insert(menu.view.groups[2].apps, 2, "UR_koreader")
        rapidjson.dump(menu, path)
        Desktop.installIcon(root)
        assert.same({"PB_Calc", "U_koreader", "U_notes"}, rapidjson.load(path).view.groups[2].apps)
        -- Even without the backup, a later update must recognize its own entry.
        local installed = util.readFromFile(path)
        assert(os.remove(backup))
        Desktop.installIcon(root)
        assert.are.equal(installed, util.readFromFile(path))
        assert.is_false(util.pathExists(backup))
    end)

    it("supports a General group without the optional apps list", function()
        assert(util.writeToFile([[{"applications":{},"view":{"groups":[{"title":"@General"}]}}]], path))
        Desktop.installIcon(root)
        assert.same({"U_koreader"}, rapidjson.load(path).view.groups[1].apps)
    end)

    local function expectUnchanged(data)
        assert(util.writeToFile(data, path))
        Desktop.installIcon(root)
        assert.are.equal(data, util.readFromFile(path))
        assert.is_false(util.pathExists(backup))
    end

    it("does not claim an explicit UR_ definition even when listed in General", function()
        local menu = rapidjson.decode(original)
        menu.applications.UR_koreader = { path = root .. "/applications/koreader.app", title = "@koreader" }
        table.insert(menu.view.groups[2].apps, "UR_koreader")
        expectUnchanged(rapidjson.encode(menu))
    end)

    it("leaves custom, hidden and moved entries alone", function()
        for key, entry in pairs({
            U_koreader = { icon = { path = "applications/icons/market_koreader.bmp" } },
            U_other = { path = "/mnt/ext1/applications/KOReader.app", visible = "0" },
            UR_koreader = { path = "applications/koreader.app", title = "Reader" },
        }) do
            local menu = rapidjson.decode(original)
            menu.applications[key] = entry
            expectUnchanged(rapidjson.encode(menu))
        end
        local menu = rapidjson.decode(original)
        table.insert(menu.view.groups[1].apps, "UR_koreader")
        expectUnchanged(rapidjson.encode(menu))
    end)

    it("skips malformed or unfamiliar layouts and incomplete installations", function()
        expectUnchanged("{")
        expectUnchanged(original .. "\0bad")
        expectUnchanged([[{"applications":[],"view":{"groups":[{"title":"@General"}]}}]])
        expectUnchanged([[{"applications":{},"view":{"groups":[{"title":"@General","apps":{}}]}}]])
        expectUnchanged([[{"applications":{},"view":{"groups":[{"title":"@Games"}]}}]])
        expectUnchanged([[{"applications":{},"view":{"groups":[{"title":"@General"},{"title":"@General"}]}}]])
        expectUnchanged([[{"applications":{},"view":{"groups":[{"title":"@General","apps":[2]}]}}]])
        os.remove(focused)
        expectUnchanged(original)
    end)

    it("rejects duplicate keys instead of choosing between conflicting definitions", function()
        expectUnchanged([[{"applications":{},"view":{"groups":[{"title":"@General","apps":["U_x"],"apps":[]}]}}]])
        expectUnchanged([[{"applications":{},"view":{"groups":[{"title":"@Games","title":"@General"}]}}]])
        expectUnchanged([[{"applications":{"U_x":{"path":"koreader.app","\u0070ath":"x.app"}},
            "view":{"groups":[{"title":"@General"}]}}]])
    end)

    it("respects read-only menus and preserves the original permissions", function()
        local C = require("ffi").C
        local file = assert(io.open(path, "rb"))
        assert.are.equal(0, C.fchmod(C.fileno(file), tonumber("444", 8)))
        Desktop.installIcon(root)
        assert.are.equal(original, util.readFromFile(path))
        assert.is_false(util.pathExists(backup))
        assert.are.equal(0, C.fchmod(C.fileno(file), tonumber("660", 8)))
        file:close()
        Desktop.installIcon(root)
        assert.are.equal("rw-rw----", lfs.attributes(path, "permissions"))
        assert.are.equal("rw-rw----", lfs.attributes(backup, "permissions"))
    end)

    it("resumes after the backup was published but the menu could not be replaced", function()
        local rename = os.rename
        local fail = stub(os, "rename", function(from, to)
            if to == path then return nil, "busy" end
            return rename(from, to)
        end)
        local ok, err = pcall(Desktop.installIcon, root)
        fail:revert()
        assert.is_false(ok)
        assert.matches("busy", err)
        assert.are.equal(original, util.readFromFile(path))
        assert.are.equal(original, util.readFromFile(backup))
        Desktop.installIcon(root)
        assert.same({"PB_Calc", "U_notes", "U_koreader"}, rapidjson.load(path).view.groups[2].apps)
        assert.is_false(util.pathExists(staged))
    end)

    it("does not commit a stale menu over a concurrent edit", function()
        local changed = original .. "\n"
        local edit = stub(ffiUtil, "fsyncDirectory", function()
            return util.writeToFile(changed, path)
        end)
        local done = Desktop.installIcon(root)
        edit:revert()
        assert.is_false(done)
        assert.is_true(Desktop.installIcon(root))
        assert.are.equal(changed, util.readFromFile(path))
        assert.are.equal(original, util.readFromFile(backup))
    end)

    it("retries a failed directory sync without reinstalling the icon", function()
        local calls = 0
        local sync = stub(ffiUtil, "fsyncDirectory", function()
            calls = calls + 1
            return calls ~= 2, "I/O error"
        end)
        local ok = pcall(Desktop.installIcon, root)
        local installed = util.readFromFile(path)
        local done = Desktop.installIcon(root)
        sync:revert()
        assert.is_false(ok)
        assert.is_true(done)
        assert.are.equal(3, calls)
        assert.are.equal(installed, util.readFromFile(path))
        assert.are.equal(original, util.readFromFile(backup))
    end)

    it("does not use an unrelated staging file as the new menu", function()
        assert(util.writeToFile("other", staged))
        expectUnchanged(original)
        assert.are.equal("other", util.readFromFile(staged))
    end)
end)
