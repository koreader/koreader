describe("KOSync wake sync", function()
    local KOSync, KOSyncQueue, KOSyncClient, UIManager, NetworkMgr, Notification, time
    local sync
    local scheduled, notifications, messages
    local connected, fake_now, elapsed
    local client
    local stubs

    local function make_stub(tbl, key, fn)
        local s = stub(tbl, key, fn)
        table.insert(stubs, s)
        return s
    end

    local function run_scheduled()
        local task = table.remove(scheduled, 1)
        assert.is_not_nil(task)
        task.action()
    end

    local function new_sync(overrides)
        local instance = setmetatable({
            settings = { username = "user", userkey = "key", auto_sync = true },
            path = "plugins/kosync.koplugin",
            ui = { document = {} },
            view = { document = { file = "a.epub" } },
            device_id = "dev-1",
            push_timestamp = 0,
            pull_timestamp = 0,
            last_page_turn_timestamp = 0,
            getDocumentDigest = function() return "doc" end,
            getMetadata = function() end,
            getLastProgress = function() return "1" end,
            getLastPercent = function() return 0.1 end,
        }, { __index = KOSync })
        if overrides then
            for k, v in pairs(overrides) do
                instance[k] = v
            end
        end
        return instance
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/kosync.koplugin/?.lua;" .. package.path
        KOSync = dofile("plugins/kosync.koplugin/main.lua")
        KOSyncQueue = require("KOSyncQueue")
        KOSyncClient = require("KOSyncClient")
        UIManager = require("ui/uimanager")
        NetworkMgr = require("ui/network/manager")
        Notification = require("ui/widget/notification")
        time = require("ui/time")
    end)

    before_each(function()
        stubs = {}
        scheduled = {}
        notifications = {}
        messages = {}
        connected = false
        fake_now = 0
        elapsed = 100000000
        client = {
            get_progress = function(_, _, _, _, callback) callback(false, nil) end,
            update_progress = function(_, _, _, _, _, _, _, _, _, callback) callback(false, 503) end,
        }
        KOSyncQueue:clear()
        KOSyncQueue._draining = nil
        KOSyncQueue._pending_done = nil

        make_stub(UIManager, "scheduleIn", function(_, seconds, action)
            table.insert(scheduled, { seconds = seconds, action = action })
        end)
        make_stub(UIManager, "unschedule", function(_, action)
            for i = #scheduled, 1, -1 do
                if scheduled[i].action == action then
                    table.remove(scheduled, i)
                end
            end
        end)
        make_stub(UIManager, "getElapsedTimeSinceBoot", function() return elapsed end)
        make_stub(UIManager, "show", function(_, widget)
            table.insert(messages, widget)
        end)
        make_stub(NetworkMgr, "isConnected", function() return connected end)
        make_stub(NetworkMgr, "isOnline", function() return false end)
        make_stub(NetworkMgr, "willRerunWhenOnline", function() return true end)
        make_stub(Notification, "notify", function(_, text, source)
            table.insert(notifications, { text = text, source = source })
        end)
        make_stub(time, "now", function() return fake_now end)
        make_stub(KOSyncClient, "new", function() return client end)

        sync = new_sync()
    end)

    after_each(function()
        for i = #stubs, 1, -1 do
            stubs[i]:revert()
        end
        stubs = nil
        KOSyncQueue:clear()
        KOSyncQueue._draining = nil
        KOSyncQueue._pending_done = nil
    end)

    it("does not poison pull_timestamp on a failed getProgress", function()
        local calls = 0
        client.get_progress = function(_, _, _, _, callback)
            calls = calls + 1
            callback(false, nil)
        end
        sync.pull_timestamp = 0
        sync:getProgress(false, false)
        assert.are.equal(0, sync.pull_timestamp)
        sync:getProgress(false, false)
        assert.are.equal(2, calls)
        assert.are.equal(0, sync.pull_timestamp)
    end)

    it("does not poison push_timestamp on a failed updateProgress", function()
        local calls = 0
        client.update_progress = function(_, _, _, _, _, _, _, _, _, callback)
            calls = calls + 1
            callback(false, 503)
        end
        sync.push_timestamp = 0
        sync:updateProgress(false, false)
        assert.are.equal(1, calls)
        assert.are.equal(0, sync.push_timestamp)
    end)

end)
