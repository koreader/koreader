describe("InkTerm session", function()
    local Session

    setup(function()
        require("commonrequire")
        package.path = "plugins/inkterm.koplugin/?.lua;" .. package.path
        Session = require("inkterm_session")
    end)

    local function world(files, env)
        local set = {}
        for _, f in ipairs(files or {}) do set[f] = true end
        return {
            exists = function(path) return set[path] == true end,
            getenv = function(name) return (env or {})[name] end,
        }
    end

    it("prefers bash and falls back to sh", function()
        local opts = world({ "/bin/bash", "/bin/sh" })
        assert.are.same({ "/bin/bash" }, Session.plan(opts).argv)
        assert.are.equal("/bin/bash", Session.plan(opts).env.SHELL)
        opts = world({ "/bin/sh" })
        assert.are.same({ "/bin/sh" }, Session.plan(opts).argv)
        assert.are.equal("/bin/sh", Session.plan(opts).env.SHELL)
    end)

    it("says xterm only when the system can describe it", function()
        assert.are.equal("vt100", Session.plan(world({})).env.TERM)
        assert.are.equal("xterm", Session.plan(world({ "/usr/share/terminfo/x/xterm" })).env.TERM)
        assert.are.equal("xterm", Session.plan(world({ "/etc/terminfo/x/xterm" })).env.TERM)
        assert.are.equal("xterm", Session.plan(world({ "/lib/terminfo/x/xterm" })).env.TERM)
        assert.are.equal("vt100", Session.plan(world({ "/usr/share/terminfo/v/vt100" })).env.TERM)
    end)

    it("looks in a custom terminfo folder too", function()
        local opts = world({ "/opt/ti/x/xterm" }, { TERMINFO = "/opt/ti" })
        local plan = Session.plan(opts)
        assert.are.equal("xterm", plan.env.TERM)
        assert.are.equal("/opt/ti", plan.env.TERMINFO)
    end)

    it("starts in the user storage on a Kindle", function()
        local opts = world({ "/mnt/us" }, { HOME = "/tmp/root" })
        opts.is_kindle = true
        local plan = Session.plan(opts)
        assert.are.equal("/mnt/us", plan.env.HOME)
        assert.are.equal("/mnt/us", plan.cwd)
    end)

    it("starts in the user's home elsewhere", function()
        local plan = Session.plan(world({ "/home/me" }, { HOME = "/home/me" }))
        assert.are.equal("/home/me", plan.env.HOME)
        assert.are.equal("/home/me", plan.cwd)
    end)

    it("starts at the top when the home folder is missing", function()
        local plan = Session.plan(world({}, { HOME = "/gone" }))
        assert.are.equal("/gone", plan.env.HOME)
        assert.are.equal("/", plan.cwd)
        plan = Session.plan(world({}))
        assert.are.equal("/", plan.env.HOME)
        assert.are.equal("/", plan.cwd)
    end)

    it("adds the KMC tools to the PATH, once", function()
        assert.are.equal("/usr/bin:/bin:/var/local/kmc/bin", Session.path("/usr/bin:/bin"))
        assert.are.equal("/var/local/kmc/bin:/bin", Session.path("/var/local/kmc/bin:/bin"))
        assert.are.equal(Session.DEFAULT_PATH .. ":/var/local/kmc/bin", Session.path(nil))
        assert.are.equal(Session.DEFAULT_PATH .. ":/var/local/kmc/bin", Session.path(""))
        local plan = Session.plan(world({}, { PATH = "/usr/sbin:/usr/bin" }))
        assert.are.equal("/usr/sbin:/usr/bin:/var/local/kmc/bin", plan.env.PATH)
    end)

    it("passes on the language and time zone but not KOReader's library path", function()
        local plan = Session.plan(world({}, {
            LANG = "en_GB.UTF-8", TZ = "UTC", LD_LIBRARY_PATH = "/mnt/us/koreader/libs", KHOME = "1",
        }))
        assert.are.equal("en_GB.UTF-8", plan.env.LANG)
        assert.are.equal("UTC", plan.env.TZ)
        assert.are.equal("1", plan.env.KHOME)
        assert.is_nil(plan.env.LD_LIBRARY_PATH)
        assert.is_nil(plan.env.USER)
    end)

    it("lets tests choose the shell and the home folder", function()
        local opts = world({ "/bin/bash", "/tmp/h" }, { KHOME_INKTERM_SHELL = "/bin/dash", KHOME_INKTERM_HOME = "/tmp/h" })
        opts.is_kindle = true
        local plan = Session.plan(opts)
        assert.are.same({ "/bin/dash" }, plan.argv)
        assert.are.equal("/tmp/h", plan.env.HOME)
        assert.are.equal("/tmp/h", plan.cwd)
    end)

    it("starts a real shell with that environment", function()
        local ffi = require("ffi")
        local VT = require("vt")
        local pty = assert(Session.start(6, 40, {
            getenv = function(name)
                if name == "KHOME_INKTERM_SHELL" then return "/bin/sh" end
                if name == "KHOME_INKTERM_HOME" then return "/tmp" end
                if name == "PATH" then return "/usr/bin:/bin" end
            end,
        }))
        local vt = VT.new(6, 40)
        local function pump(seconds)
            local t = 0
            while t < seconds do
                local data = pty:read()
                if data == nil then return end
                if #data > 0 then vt:write(data) end
                ffi.C.usleep(20000)
                t = t + 0.02
            end
        end
        pump(0.3)
        pty:write("echo $HOME-$PWD; echo $PATH\r")
        pump(0.6)
        local text = vt:screenText()
        pty:close()
        assert.is_truthy(text:find("/tmp-/tmp", 1, true), text)
        assert.is_truthy(text:find("/usr/bin:/bin:/var/local/kmc/bin", 1, true), text)
    end)
end)
