describe("khomestore session file", function()
    local DataStorage, Secrets, ffiUtil, lfs
    local dir

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomestore.koplugin/?.lua;" .. package.path
        DataStorage = require("datastorage")
        Secrets = require("khomestore_secrets")
        ffiUtil = require("ffi/util")
        lfs = require("libs/libkoreader-lfs")
        dir = DataStorage:getDataDir() .. "/secrets-spec"
    end)

    before_each(function()
        ffiUtil.purgeDir(dir)
        Secrets.file = dir .. "/private/store.session"
    end)

    teardown(function()
        ffiUtil.purgeDir(dir)
        Secrets.file = nil
    end)

    it("keeps the default file out of the way", function()
        Secrets.file = nil
        local path = Secrets.path()
        if require("device"):isKindle() then
            assert.are.equal("/var/local/khome/store.session", path)
        else
            assert.are.equal(DataStorage:getSettingsDir() .. "/khomestore.session", path)
        end
    end)

    it("round-trips a session", function()
        local session = { provider = "mock", account = "reader@example.com", token = "tök\"en\n/\\ with odd bytes" }
        assert.is_true(Secrets.save(session))
        assert.are.same(session, Secrets.load())
    end)

    it("creates the file with mode 600, in a private folder", function()
        assert.is_true(Secrets.save({ token = "s3cret" }))
        assert.are.equal("rw-------", lfs.attributes(Secrets.file, "permissions"))
        assert.are.equal("rwx------", lfs.attributes(dir .. "/private", "permissions"))
        assert.is_nil(lfs.attributes(Secrets.file .. ".tmp", "mode"))
    end)

    it("ends up with mode 600 even when a lax file was there before", function()
        assert.is_true(Secrets.save({ token = "one" }))
        for __, name in ipairs{ Secrets.file, Secrets.file .. ".tmp" } do
            local f = assert(io.open(name, "w"))
            f:write("old")
            f:close()
            assert.are.equal(0, os.execute("chmod 644 '" .. name .. "'"))
        end
        assert.is_true(Secrets.save({ token = "two" }))
        assert.are.equal("rw-------", lfs.attributes(Secrets.file, "permissions"))
        assert.are.same({ token = "two" }, Secrets.load())
    end)

    it("keeps mode 600 under a permissive umask", function()
        local ffi = require("ffi")
        pcall(ffi.cdef, "unsigned int umask(unsigned int);")
        local old = ffi.C.umask(0)
        local ok = Secrets.save({ token = "s3cret" })
        ffi.C.umask(old)
        assert.is_true(ok)
        assert.are.equal("rw-------", lfs.attributes(Secrets.file, "permissions"))
    end)

    it("replaces an older session", function()
        assert.is_true(Secrets.save({ token = "one", account = "a" }))
        assert.is_true(Secrets.save({ token = "two" }))
        assert.are.same({ token = "two" }, Secrets.load())
    end)

    it("loads nothing when there is no file, or it is damaged", function()
        assert.is_nil(Secrets.load())
        require("util").makePath(dir .. "/private")
        local f = assert(io.open(Secrets.file, "w"))
        f:write("{ not json")
        f:close()
        assert.is_nil(Secrets.load())
        f = assert(io.open(Secrets.file, "w"))
        f:close()
        assert.is_nil(Secrets.load())
    end)

    it("clears the session", function()
        assert.is_true(Secrets.save({ token = "one" }))
        Secrets.clear()
        assert.is_nil(lfs.attributes(Secrets.file, "mode"))
        assert.is_nil(Secrets.load())
        Secrets.clear() -- twice is fine
    end)

    it("refuses what is not a session and reports a folder it can't write to", function()
        assert.is_false(Secrets.save("token"))
        assert.is_false(Secrets.save(nil))
        require("util").makePath(dir)
        local f = assert(io.open(dir .. "/blocker", "w"))
        f:close()
        Secrets.file = dir .. "/blocker/store.session"
        assert.is_false(Secrets.save({ token = "one" }))
    end)

    it("never writes the secret to the log", function()
        local logger = require("logger")
        local logged = {}
        local originals = {}
        for __, level in ipairs{ "dbg", "info", "warn", "err" } do
            originals[level] = logger[level]
            logger[level] = function(...)
                for i = 1, select("#", ...) do
                    table.insert(logged, tostring((select(i, ...))))
                end
            end
        end
        Secrets.save({ token = "s3cret-token-value" })
        Secrets.load()
        Secrets.clear()
        Secrets.file = dir .. "/missing-parent-is-a-file"
        local f = io.open(dir .. "/missing-parent-is-a-file", "w")
        if f then f:close() end
        Secrets.file = dir .. "/missing-parent-is-a-file/x"
        Secrets.save({ token = "s3cret-token-value" })
        for level, fn in pairs(originals) do
            logger[level] = fn
        end
        assert.is_nil(table.concat(logged, " "):find("s3cret", 1, true))
    end)
end)
