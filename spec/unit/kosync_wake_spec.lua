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

    it("pulls once after a settle delay when connectivity returns during the wake poll", function()
        local pulls = {}
        sync.getProgress = function(_, ensure_networking, interactive, done_func)
            table.insert(pulls, { ensure_networking, interactive })
            if done_func then done_func(true) end
        end
        sync:_onResume()
        assert.are.equal(1, #scheduled)
        assert.are.equal(1, scheduled[1].seconds)
        assert.are.equal(0, #notifications)
        assert.are.equal(0, #messages)

        run_scheduled()
        assert.are.equal(1, #scheduled)
        assert.are.equal(0, #pulls)

        connected = true
        fake_now = time.s(1)
        run_scheduled()
        assert.are.equal(1, #scheduled)
        assert.are.equal(2, scheduled[1].seconds)
        assert.are.equal(0, #pulls)

        fake_now = time.s(3)
        run_scheduled()
        assert.are.equal(1, #pulls)
        assert.are.same({ false, false }, pulls[1])
        assert.are.equal(0, #scheduled)
        assert.are.equal(0, #notifications)
        assert.are.equal(0, #messages)
        assert.is_false(sync.wake_sync_active)
    end)

    it("lets NetworkConnected satisfy an active wake sync first", function()
        local pulls = 0
        sync.getProgress = function(_, _, _, done_func)
            pulls = pulls + 1
            if done_func then done_func(true) end
        end
        sync:_onResume()
        assert.are.equal(1, #scheduled)
        connected = true
        sync:_onNetworkConnected()
        assert.are.equal(0, pulls)
        assert.are.equal(1, #scheduled)
        assert.are.equal(2, scheduled[1].seconds)
        run_scheduled()
        assert.are.equal(1, pulls)
        assert.are.equal(0, #scheduled)
        assert.is_false(sync.wake_sync_active)
        assert.are.equal(0, #notifications)
        assert.are.equal(0, #messages)
    end)

    it("retries a failed wake pull until the deadline and then notifies", function()
        local pulls = 0
        sync.getProgress = function(_, _, _, done_func)
            pulls = pulls + 1
            if done_func then done_func(false) end
        end
        sync:_onResume()
        connected = true
        fake_now = time.s(1)
        run_scheduled()
        assert.are.equal(1, #scheduled)
        assert.are.equal(2, scheduled[1].seconds)
        fake_now = time.s(3)
        run_scheduled()
        assert.are.equal(1, pulls)
        assert.are.equal(1, #scheduled)
        assert.are.equal(3, scheduled[1].seconds)
        assert.is_true(sync.wake_sync_active)

        fake_now = time.s(6)
        run_scheduled()
        assert.are.equal(2, pulls)
        assert.are.equal(1, #scheduled)
        assert.are.equal(3, scheduled[1].seconds)

        fake_now = time.s(20)
        run_scheduled()
        assert.are.equal(2, pulls)
        assert.are.equal(0, #scheduled)
        assert.is_false(sync.wake_sync_active)
        assert.are.equal(0, #notifications)
        assert.are.equal(1, #messages)
        assert.are.equal(5, messages[1].timeout)
        assert.is_truthy(messages[1].text:find("Could not sync progress: Wi-Fi did not connect.", 1, true))
    end)

    it("notifies once on expiry when Wi-Fi never connects", function()
        local pulls = 0
        sync.getProgress = function() pulls = pulls + 1 end
        sync:_onResume()
        assert.are.equal(0, #notifications)
        fake_now = time.s(20)
        run_scheduled()
        assert.are.equal(0, pulls)
        assert.are.equal(0, #notifications)
        assert.are.equal(1, #messages)
        assert.are.equal(5, messages[1].timeout)
        assert.is_truthy(messages[1].text:find("Could not sync progress: Wi-Fi did not connect.", 1, true))
        assert.are.equal(0, #scheduled)
        assert.is_false(sync.wake_sync_active)
    end)

    it("does not let NetworkDisconnecting swallow the wake-sync timeout toast", function()
        sync.getProgress = function() end
        sync:_onResume()
        assert.are.equal(1, #scheduled)
        sync:_onNetworkDisconnecting()
        assert.is_true(sync.wake_sync_active)
        assert.are.equal(1, #scheduled)
        fake_now = time.s(20)
        run_scheduled()
        assert.are.equal(0, #notifications)
        assert.are.equal(1, #messages)
        assert.is_truthy(messages[1].text:find("Could not sync progress: Wi-Fi did not connect.", 1, true))
        assert.is_false(sync.wake_sync_active)
    end)

    it("clears pending wake sync on CloseDocument without an open document", function()
        local pulls = 0
        sync.getProgress = function() pulls = pulls + 1 end
        sync.getDocumentDigest = function() return nil end
        sync.onResume = function() end
        sync.onSuspend = function() end
        sync.onNetworkConnected = function() end
        sync.onNetworkDisconnecting = function() end
        sync:_onResume()
        assert.are.equal(1, #scheduled)
        sync.ui.document = nil
        sync:_onCloseDocument()
        assert.are.equal(0, #scheduled)
        assert.are.equal(0, pulls)
        assert.is_false(sync.wake_sync_active)
        assert.is_nil(sync.onResume)
        assert.is_nil(sync.onSuspend)
        assert.is_nil(sync.onNetworkConnected)
        assert.is_nil(sync.onNetworkDisconnecting)
    end)

    it("clears pending wake sync on Suspend", function()
        sync:_onResume()
        assert.are.equal(1, #scheduled)
        sync:_onSuspend()
        assert.are.equal(0, #scheduled)
        assert.is_false(sync.wake_sync_active)
        assert.is_nil(sync.wake_sync_deadline)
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

    it("invokes pending done callbacks for a concurrent drain", function()
        KOSyncQueue:push({ document = "a", progress = "1" })
        local pending
        local done1, done2 = 0, 0
        local send2_called = false
        KOSyncQueue:drain(function(_, callback) pending = callback end, function(sent)
            assert.are.equal(1, sent)
            done1 = done1 + 1
        end)
        KOSyncQueue:drain(function()
            send2_called = true
        end, function(sent)
            assert.are.equal(1, sent)
            done2 = done2 + 1
        end)
        assert.are.equal(0, done1)
        assert.are.equal(0, done2)
        pending(true)
        assert.are.equal(1, done1)
        assert.are.equal(1, done2)
        assert.is_false(send2_called)
        assert.is_nil(KOSyncQueue._pending_done)
        assert.are.equal(0, KOSyncQueue:count())
    end)

    it("never calls isOnline during Resume handling", function()
        sync.getProgress = function() end
        sync:_onResume()
        connected = true
        fake_now = time.s(1)
        run_scheduled()
        assert.stub(NetworkMgr.isOnline).was.called(0)
    end)
end)
