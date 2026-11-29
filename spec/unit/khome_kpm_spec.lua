describe("khome KPM apps", function()
    local KPM, C, ffi, tmp

    local SCHEMA = [[
CREATE TABLE repositories (id TEXT PRIMARY KEY NOT NULL, url TEXT NOT NULL, name TEXT NOT NULL, description TEXT NOT NULL) STRICT;
CREATE TABLE packages (repository TEXT NOT NULL REFERENCES repositories(id) ON DELETE CASCADE, id TEXT NOT NULL, name TEXT NOT NULL, author TEXT NOT NULL, description TEXT NOT NULL, PRIMARY KEY (repository, id)) STRICT;
CREATE TABLE artifacts (repository TEXT NOT NULL, id TEXT NOT NULL, url TEXT NOT NULL, version_major INTEGER NOT NULL, version_minor INTEGER NOT NULL, version_patch INTEGER NOT NULL, PRIMARY KEY (repository, id, url)) STRICT;
CREATE TABLE installed_packages (id TEXT PRIMARY KEY NOT NULL, repository TEXT NOT NULL, name TEXT NOT NULL, author TEXT NOT NULL, description TEXT NOT NULL, version_major INTEGER NOT NULL, version_minor INTEGER NOT NULL, version_patch INTEGER NOT NULL, installed_as_dependency INTEGER NOT NULL) STRICT;
INSERT INTO repositories VALUES ('kindlemodding','https://repo.kindlemodding.org/manifest.v2.json','Official KMC Repo','The official KMC repo');
INSERT INTO packages VALUES ('kindlemodding','kterm','kTerm','B. Fabiszewski','Terminal emulator');
INSERT INTO packages VALUES ('kindlemodding','koreader','KOReader','KOReader Team','Ebook reader');
INSERT INTO packages VALUES ('kindlemodding','jobman','Jobman','KindleTweaks','Jailbreak manager');
INSERT INTO artifacts VALUES ('kindlemodding','kterm','a/kterm_2.6.0.kpkg',2,6,0);
INSERT INTO artifacts VALUES ('kindlemodding','kterm','a/kterm_2.6.1.kpkg',2,6,1);
INSERT INTO artifacts VALUES ('kindlemodding','kterm','a/kterm_2.10.0.kpkg',2,10,0);
INSERT INTO artifacts VALUES ('kindlemodding','koreader','a/koreader_2026.7.1.kpkg',2026,7,1);
INSERT INTO artifacts VALUES ('kindlemodding','jobman','a/jobman_1.3.0.kpkg',1,3,0);
INSERT INTO installed_packages VALUES ('kterm','kindlemodding','kTerm','B. Fabiszewski','Terminal emulator',2,6,0,0);
INSERT INTO installed_packages VALUES ('koreader','kindlemodding','KOReader','KOReader Team','Ebook reader',2026,7,1,0);
INSERT INTO installed_packages VALUES ('mytool','local','MyTool','me','Local package',0,1,0,0);
]]

    setup(function()
        require("commonrequire")
        package.path = "plugins/khome.koplugin/?.lua;" .. package.path
        ffi = require("ffi")
        pcall(ffi.cdef, "int setenv(const char *name, const char *value, int overwrite); int unsetenv(const char *name);")
        local lfs = require("libs/libkoreader-lfs")
        tmp = os.tmpname()
        os.remove(tmp)
        lfs.mkdir(tmp)
        lfs.mkdir(tmp .. "/packages")
        lfs.mkdir(tmp .. "/packages/kterm")
        io.open(tmp .. "/packages/kterm/launch.sh", "w"):close()
        io.open(tmp .. "/kpm", "w"):close()

        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(tmp .. "/kpm.db")
        conn:exec(SCHEMA)
        conn:close()

        -- The paths are read from the environment when the modules load.
        ffi.C.setenv("KHOME_KPM_DB", tmp .. "/kpm.db", 1)
        ffi.C.setenv("KHOME_KPM_PKGS", tmp .. "/packages", 1)
        ffi.C.setenv("KHOME_KPM", tmp .. "/kpm", 1)
        package.loaded["khome_common"] = nil
        package.loaded["khome_kpm"] = nil
        C = require("khome_common")
        KPM = require("khome_kpm")
    end)

    teardown(function()
        for _, name in ipairs({ "KHOME_KPM_DB", "KHOME_KPM_PKGS", "KHOME_KPM" }) do ffi.C.unsetenv(name) end
        package.loaded["khome_common"] = nil
        package.loaded["khome_kpm"] = nil
        os.execute("rm -rf '" .. tmp .. "'")
    end)

    local function byId(list)
        local map = {}
        for _, pkg in ipairs(list) do map[pkg.id] = pkg end
        return map
    end

    it("lists KPM's packages from its own database, sorted by name", function()
        local list, err = KPM.list()
        assert.is_nil(err)
        assert.are.equal(4, #list)
        local names = {}
        for _, pkg in ipairs(list) do table.insert(names, pkg.name) end
        assert.are.same({ "Jobman", "KOReader", "kTerm", "MyTool" }, names)
    end)

    it("knows what is installed, what can be updated and what can be opened", function()
        local pkgs = byId(KPM.list())
        assert.are.equal("2.6.0", pkgs.kterm.installed)
        assert.are.equal("2.10.0", pkgs.kterm.latest) -- 2.10 is newer than 2.6.1
        assert.is_true(pkgs.kterm.upgradable)
        assert.is_true(pkgs.kterm.launchable)
        assert.is_nil(pkgs.jobman.installed)
        assert.is_false(pkgs.jobman.upgradable)
        assert.is_false(pkgs.jobman.launchable)
        assert.are.equal("0.1.0", pkgs.mytool.installed) -- installed by hand, not in any repository
        assert.is_nil(pkgs.mytool.latest)
    end)

    it("never lets KPM replace the running reader", function()
        local pkgs = byId(KPM.list())
        assert.is_true(pkgs.koreader.protected)
        assert.is_false(pkgs.kterm.protected)
    end)

    it("compares versions as numbers", function()
        assert.are.equal(1, KPM.compareVersions("2.10.0", "2.6.1"))
        assert.are.equal(-1, KPM.compareVersions("1.9.9", "2.0.0"))
        assert.are.equal(0, KPM.compareVersions("1.2.3", "1.2.3"))
        assert.are.equal(0, KPM.compareVersions(nil, "0.0.0"))
    end)

    it("quotes everything that goes to a shell, and only accepts plain package ids", function()
        assert.are.equal("'" .. tmp .. "/kpm' '-y' 'install' 'kterm'", KPM.command("-y", "install", "kterm"))
        assert.truthy(KPM.command("launch", "a'b; reboot"):find([['a'\''b; reboot']], 1, true))
        assert.is_true(C.isSafeId("kterm"))
        assert.is_true(C.isSafeId("my-tool_2.0"))
        for _, bad in ipairs({ "", "a b", "a;b", "$(reboot)", "a/b", "../x", "a'b" }) do
            assert.is_false(C.isSafeId(bad), bad)
        end
        assert.is_false(C.isSafeId(nil))
    end)

    it("explains when KPM has no package list yet", function()
        os.rename(tmp .. "/kpm.db", tmp .. "/kpm.db.away")
        local list, err = KPM.list()
        assert.is_nil(list)
        assert.truthy(err:find("Refresh", 1, true))
        os.rename(tmp .. "/kpm.db.away", tmp .. "/kpm.db")
        assert.is_true(KPM.isInstalled())
    end)
end)
