describe("khome automatic time", function()
    local Time

    setup(function()
        require("commonrequire")
        package.path = "plugins/khome.koplugin/?.lua;" .. package.path
        Time = require("khome_time")
    end)

    local function which(found)
        return function(name) return found[name] end
    end

    it("uses busybox's ntpd when that is what the device has", function()
        assert.are.equal("ntpd -q -n -p pool.ntp.org",
            Time.command(which{ ntpd = "/usr/sbin/ntpd" }, function() return "/bin/busybox" end))
    end)

    it("doesn't trust an ntpd that isn't busybox's, and falls back to ntpdate (what Kindles have)", function()
        assert.are.equal("ntpdate pool.ntp.org",
            Time.command(which{ ntpd = "/usr/sbin/ntpd", ntpdate = "/usr/sbin/ntpdate" }, function() return nil end))
        assert.are.equal("ntpdate pool.ntp.org", Time.command(which{ ntpdate = "/usr/sbin/ntpdate" }, function() return nil end))
    end)

    it("has no command on a device with neither", function()
        assert.is_nil(Time.command(which{}, function() return nil end))
        assert.is_nil(Time.command(which{ ntpd = "/usr/sbin/ntpd" }, function() return "/usr/sbin/chronyd" end))
    end)

    it("is due every few hours, and at once if the clock went backwards", function()
        assert.is_true(Time.due(100000, nil))
        assert.is_true(Time.due(100000, 0))
        assert.is_false(Time.due(100000, 100000 - 60))
        assert.is_false(Time.due(100000, 100000 - Time.EVERY + 1))
        assert.is_true(Time.due(100000, 100000 - Time.EVERY))
        assert.is_true(Time.due(100000, 200000))
        assert.is_true(Time.due(100000, "garbage"))
    end)

    it("is on unless turned off", function()
        G_reader_settings:delSetting("khome_auto_time")
        assert.is_true(Time.enabled())
        Time.setEnabled(false)
        assert.is_false(Time.enabled())
        Time.setEnabled(true)
        assert.is_true(Time.enabled())
        G_reader_settings:delSetting("khome_auto_time")
    end)

    it("gives up on a silent server, and only then touches the hardware clock", function()
        local script = Time.script("ntpdate pool.ntp.org")
        assert.truthy(script:find("ntpdate pool.ntp.org >/dev/null 2>&1 &", 1, true))
        assert.truthy(script:find("i=" .. Time.TIMEOUT, 1, true))
        local fail, hwclock = script:find("[ $rc -eq 0 ] || exit $rc", 1, true), script:find("hwclock -u -w", 1, true)
        assert.is_true(fail < hwclock)
        -- A stand-in that fails must make the whole script fail, without writing the clock.
        local rc = os.execute("( " .. Time.script("false"):gsub("hwclock", "echo SHOULD-NOT-RUN; hwclock") .. " ) >/tmp/khome-time-spec.out 2>&1")
        assert.is_true(rc ~= 0)
        local f = io.open("/tmp/khome-time-spec.out")
        assert.is_nil(f:read("*a"):find("SHOULD-NOT-RUN", 1, true))
        f:close()
        os.remove("/tmp/khome-time-spec.out")
    end)

    it("does nothing, politely, on a device that can't set its clock", function()
        -- The test runner is not root.
        assert.is_false(Time.available())
        local answered
        assert.is_false(Time.sync(function(ok) answered = ok end))
        assert.is_false(answered)
        assert.is_false(Time.maybeSync())
    end)
end)
