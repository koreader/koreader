describe("khome safe mode", function()
    local ffi, PluginLoader

    local addon_dir

    setup(function()
        require("commonrequire")
        ffi = require("ffi")
        pcall(ffi.cdef, "int setenv(const char *name, const char *value, int overwrite); int unsetenv(const char *name);")
        PluginLoader = require("pluginloader")
        -- A third-party plugin, where add-ons live: an extra plugin folder.
        addon_dir = os.tmpname()
        os.remove(addon_dir)
        local lfs = require("libs/libkoreader-lfs")
        lfs.mkdir(addon_dir)
        lfs.mkdir(addon_dir .. "/addon.koplugin")
        for _, name in ipairs({ "main.lua", "_meta.lua" }) do
            local f = io.open(addon_dir .. "/addon.koplugin/" .. name, "w")
            f:write("return { fullname = 'Add-on' }\n")
            f:close()
        end
        G_reader_settings:saveSetting("extra_plugin_paths", { addon_dir })
    end)

    teardown(function()
        ffi.C.unsetenv("KHOME_SAFE")
        G_reader_settings:delSetting("extra_plugin_paths")
        os.execute("rm -rf '" .. addon_dir .. "'")
    end)

    local function discovered()
        local by_name = {}
        for _, plugin in ipairs(PluginLoader:_discover()) do
            by_name[plugin.name] = plugin
        end
        return by_name
    end

    it("loads add-on plugins in a normal session", function()
        ffi.C.unsetenv("KHOME_SAFE")
        local plugins = discovered()
        assert.is_false(plugins.addon.disabled)
        assert.is_false(plugins.khome.disabled)
    end)

    it("leaves add-on plugins out in safe mode, but keeps khome's own", function()
        ffi.C.setenv("KHOME_SAFE", "1", 1)
        local plugins = discovered()
        assert.is_true(plugins.addon.disabled)
        for _, name in ipairs({ "khome", "inkterm", "khomestore" }) do
            assert.is_truthy(plugins[name], name .. " should be discovered")
            assert.is_false(plugins[name].disabled, name .. " must stay enabled")
        end
        -- Stock built-ins stay too.
        assert.is_false(plugins.coverbrowser.disabled)
    end)

    it("does not write safe mode into the settings", function()
        ffi.C.setenv("KHOME_SAFE", "1", 1)
        discovered()
        assert.is_falsy(G_reader_settings:isTrue("plugins_disable_external"))
        ffi.C.unsetenv("KHOME_SAFE")
        assert.is_false(discovered().addon.disabled)
    end)
end)
