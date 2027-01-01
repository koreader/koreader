describe("PocketBook Applications menu", function()
    local Desktop, ffiUtil, lfs, rapidjson, util
    local root, path, backup
    local original = [[{
        "version": "8",
        "applications": {"_comment": ["U_koreader"], "U_notes": {"title": "Заметки", "id": 9007199254740993}},
        "view": {"groups": [
            {"title": "@Games", "apps": ["PB_Chess"]},
            {"title": "@General", "apps": ["PB_Calc", "U_notes"]}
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
        assert(util.makePath(root .. "/system/config/desktop"))
        assert(util.makePath(root .. "/applications/koreader"))
        assert(util.writeToFile("launcher", root .. "/applications/koreader.app"))
        assert(util.writeToFile("normal", root .. "/applications/koreader/koreader.bmp"))
        assert(util.writeToFile("focused", root .. "/applications/koreader/koreader_f.bmp"))
        assert(util.writeToFile(original, path))
    end)

    after_each(function()
        ffiUtil.purgeDir(root)
    end)

    it("retries an interrupted startup, then skips the menu for the rest of the revision", function()
        local inkview = package.loaded["ffi/inkview"]
        package.replace("ffi/inkview", { GetDeviceModel = function() return "PB710" end })
        local device = require("device/pocketbook/device")
        package.replace("ffi/inkview", inkview)
        package.unload("device/pocketbook/device")
        device.home_dir = root

        local pending
        local uimgr = { tickAfterNext = function(_, action) pending = action end }
        -- The first process exits after recording the version, before the next UI tick.
        device:UIManagerReady(uimgr)
        assert.is_function(pending)
        pending = nil
        device:UIManagerReady(uimgr)
        assert.is_function(pending)
        pending()
        assert.are.equal(original, util.readFromFile(backup))
        pending = nil
        device:UIManagerReady(uimgr)
        assert.is_nil(pending)
        G_reader_settings:delSetting("pocketbook_desktop_revision")
    end)

    it("adds the launcher and both icons to General once and saves the original menu", function()
        Desktop.installIcon(root)
        local expected = rapidjson.decode(original)
        expected.applications.U_koreader = {
            title = "KOReader",
            path = root .. "/applications/koreader.app",
            icon = { path = "applications/koreader/koreader.bmp" },
            focused_icon = { path = "applications/koreader/koreader_f.bmp" },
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
        os.remove(root .. "/applications/koreader/koreader_f.bmp")
        expectUnchanged(original)
    end)

    it("leaves the live file intact if saving the backup or replacing the menu fails", function()
        for _, op in ipairs({"fsyncDirectory", "rename"}) do
            local fail = stub(op == "rename" and os or ffiUtil, op, function() return nil, "read-only" end)
            local ok, err = pcall(Desktop.installIcon, root)
            fail:revert()
            assert.stub(fail).was_called(1)
            assert.is_false(ok)
            assert.matches("read%-only", err)
            assert.are.equal(original, util.readFromFile(path))
            for name in lfs.dir(root .. "/system/config/desktop") do
                if name ~= "." and name ~= ".." then
                    assert.are.equal("view.json", name)
                end
            end
        end
    end)
end)
