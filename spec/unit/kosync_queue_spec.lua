describe("KOSyncQueue module", function()
    local KOSyncQueue
    local orig_time
    local client_stub
    local schedule_stub
    local online_stub
    local bookkeeping_stub

    setup(function()
        require("commonrequire")
        package.path = "plugins/kosync.koplugin/?.lua;" .. package.path
        KOSyncQueue = require("KOSyncQueue")
    end)

    before_each(function()
        KOSyncQueue:clear()
        orig_time = os.time -- luacheck: ignore
    end)

    after_each(function()
        if bookkeeping_stub then
            bookkeeping_stub:revert()
            bookkeeping_stub = nil
        end
        KOSyncQueue:clear()
        if client_stub then
            client_stub:revert()
            client_stub = nil
        end
        if schedule_stub then
            schedule_stub:revert()
            schedule_stub = nil
        end
        if online_stub then
            online_stub:revert()
            online_stub = nil
        end
        os.time = orig_time -- luacheck: ignore
    end)

    it("should start with an empty queue", function()
        assert.are.equal(0, KOSyncQueue:count())
    end)

    it("should push and persist an item", function()
        KOSyncQueue:push({
            document = "abc123",
            progress = "100",
            percentage = 0.5,
            device = "TestDevice",
            device_id = "dev-1",
        })
        assert.are.equal(1, KOSyncQueue:count())
    end)

    it("should deduplicate same document on same day", function()
        KOSyncQueue:push({
            document = "abc123",
            progress = "100",
            percentage = 0.5,
            device = "TestDevice",
            device_id = "dev-1",
        })
        KOSyncQueue:push({
            document = "abc123",
            progress = "200",
            percentage = 0.75,
            device = "TestDevice",
            device_id = "dev-1",
        })
        assert.are.equal(1, KOSyncQueue:count())
        local queue = KOSyncQueue:load()
        assert.are.equal("200", queue[1].progress)
    end)

    it("should keep entries from different days for same document", function()
        -- Push an entry "from yesterday"
        local yesterday = os.time() - 86400
        os.time = function() return yesterday end -- luacheck: ignore
        KOSyncQueue:push({
            document = "abc123",
            progress = "100",
            percentage = 0.5,
            device = "TestDevice",
            device_id = "dev-1",
        })
        -- Push an entry "today"
        os.time = orig_time -- luacheck: ignore
        KOSyncQueue:push({
            document = "abc123",
            progress = "200",
            percentage = 0.75,
            device = "TestDevice",
            device_id = "dev-1",
        })
        assert.are.equal(2, KOSyncQueue:count())
    end)

    it("should keep different documents on same day", function()
        KOSyncQueue:push({
            document = "book1",
            progress = "100",
            percentage = 0.5,
            device = "TestDevice",
            device_id = "dev-1",
        })
        KOSyncQueue:push({
            document = "book2",
            progress = "50",
            percentage = 0.25,
            device = "TestDevice",
            device_id = "dev-1",
        })
        assert.are.equal(2, KOSyncQueue:count())
    end)

    it("should expire entries older than 4 weeks", function()
        -- Push an entry "5 weeks ago"
        local old = os.time() - (35 * 86400)
        os.time = function() return old end -- luacheck: ignore
        KOSyncQueue:push({
            document = "old_book",
            progress = "100",
            percentage = 0.5,
            device = "TestDevice",
            device_id = "dev-1",
        })
        -- Push a new entry (triggers expiry filter)
        os.time = orig_time -- luacheck: ignore
        KOSyncQueue:push({
            document = "new_book",
            progress = "50",
            percentage = 0.25,
            device = "TestDevice",
            device_id = "dev-1",
        })
        assert.are.equal(1, KOSyncQueue:count())
        local queue = KOSyncQueue:load()
        assert.are.equal("new_book", queue[1].document)
    end)

    it("should drain successfully", function()
        KOSyncQueue:push({ document = "a", progress = "1", percentage = 0.1, device = "D", device_id = "d1" })
        KOSyncQueue:push({ document = "b", progress = "2", percentage = 0.2, device = "D", device_id = "d1" })

        local sent
        KOSyncQueue:drain(function(_, callback) callback(true) end, function(count) sent = count end)
        assert.are.equal(2, sent)
        assert.are.equal(0, KOSyncQueue:count())
    end)

    it("should stop draining on first failure and keep remaining", function()
        KOSyncQueue:push({ document = "a", progress = "1", percentage = 0.1, device = "D", device_id = "d1" })
        KOSyncQueue:push({ document = "b", progress = "2", percentage = 0.2, device = "D", device_id = "d1" })
        KOSyncQueue:push({ document = "c", progress = "3", percentage = 0.3, device = "D", device_id = "d1" })

        local call_count = 0
        local sent
        KOSyncQueue:drain(function(_, callback)
            call_count = call_count + 1
            callback(call_count <= 1) -- first succeeds, second fails
        end, function(count) sent = count end)
        assert.are.equal(1, sent)
        assert.are.equal(2, KOSyncQueue:count())
    end)

    it("should wait for callbacks and retain a failed item for retry", function()
        KOSyncQueue:push({ document = "a", progress = "1" })
        KOSyncQueue:push({ document = "b", progress = "2" })
        KOSyncQueue:push({ document = "c", progress = "3" })
        local pending, sent
        local documents = {}
        local function send(item, callback)
            table.insert(documents, item.document)
            pending = callback
        end
        KOSyncQueue:drain(send, function(count) sent = count end)
        assert.are.same({ "a" }, documents)
        assert.are.equal(3, KOSyncQueue:count())
        assert.is_nil(sent)

        pending(true)
        assert.are.same({ "a", "b" }, documents)
        assert.are.equal(2, KOSyncQueue:count())
        assert.is_nil(sent)
        pending(false)
        assert.are.equal(1, sent)
        assert.are.same({ "a", "b" }, documents)
        assert.are.equal("b", KOSyncQueue:load()[1].document)

        KOSyncQueue:drain(send, function(count) sent = count end)
        assert.are.same({ "a", "b", "b" }, documents)
        pending(true)
        assert.are.same({ "a", "b", "b", "c" }, documents)
        pending(true)
        assert.are.equal(2, sent)
        assert.are.equal(0, KOSyncQueue:count())
    end)

    it("should keep additions made during a successful drain", function()
        KOSyncQueue:push({ document = "a", progress = "1" })
        local pending
        KOSyncQueue:drain(function(_, callback) pending = callback end)
        KOSyncQueue:push({ document = "b", progress = "2" })
        pending(true)
        assert.are.equal(1, KOSyncQueue:count())
        assert.are.equal("b", KOSyncQueue:load()[1].document)
    end)

    it("should keep additions made during a failed drain", function()
        KOSyncQueue:push({ document = "a", progress = "1" })
        local pending
        KOSyncQueue:drain(function(_, callback) pending = callback end)
        KOSyncQueue:push({ document = "b", progress = "2" })
        pending(false)
        assert.are.equal(2, KOSyncQueue:count())
    end)

    it("should keep same-second replacements of an in-flight item", function()
        local now = os.time()
        os.time = function() return now end -- luacheck: ignore
        KOSyncQueue:push({ document = "a", progress = "1", metadata = { title = "Old" } })
        local pending
        KOSyncQueue:drain(function(_, callback) pending = callback end)
        KOSyncQueue:push({ document = "a", progress = "1", metadata = { title = "New" } })
        pending(true)
        assert.are.equal(1, KOSyncQueue:count())
        assert.are.equal("New", KOSyncQueue:load()[1].metadata.title)
    end)

    it("should skip snapshot items replaced before their turn", function()
        KOSyncQueue:push({ document = "a", progress = "1" })
        KOSyncQueue:push({ document = "b", progress = "2" })
        local pending
        local documents = {}
        KOSyncQueue:drain(function(item, callback)
            table.insert(documents, item.document)
            pending = callback
        end)
        KOSyncQueue:push({ document = "b", progress = "3" })
        pending(true)
        assert.are.same({ "a" }, documents)
        assert.are.equal("3", KOSyncQueue:load()[1].progress)
    end)

    it("should ignore overlapping drains", function()
        KOSyncQueue:push({ document = "a", progress = "1" })
        local pending
        KOSyncQueue:drain(function(_, callback) pending = callback end)
        KOSyncQueue:drain(function() error("duplicate send") end)
        assert.are.equal(1, KOSyncQueue:count())
        pending(true)
        assert.are.equal(0, KOSyncQueue:count())
    end)

    it("should retain items when sending throws and allow another drain", function()
        KOSyncQueue:push({ document = "a", progress = "1" })
        local sent
        KOSyncQueue:drain(function() error("request setup failed") end, function(count) sent = count end)
        assert.are.equal(0, sent)
        assert.are.equal(1, KOSyncQueue:count())
        KOSyncQueue:drain(function(_, callback) callback(true) end)
        assert.are.equal(0, KOSyncQueue:count())
    end)

    it("should complete an empty drain without sending", function()
        local sent
        KOSyncQueue:drain(function() error("empty queue") end, function(count) sent = count end)
        assert.are.equal(0, sent)
    end)

    it("should ignore duplicate callbacks while the next upload is pending", function()
        KOSyncQueue:push({ document = "a", progress = "1" })
        KOSyncQueue:push({ document = "b", progress = "2" })
        local callbacks = {}
        local completions = 0
        KOSyncQueue:drain(function(_, callback)
            table.insert(callbacks, callback)
        end, function(sent)
            assert.are.equal(2, sent)
            completions = completions + 1
        end)
        callbacks[1](true)
        callbacks[1](true)
        callbacks[1](false)
        assert.are.equal(2, #callbacks)
        assert.are.equal(0, completions)
        assert.are.equal(1, KOSyncQueue:count())
        callbacks[2](true)
        callbacks[2](false)
        assert.are.equal(1, completions)
        assert.is_nil(KOSyncQueue._draining)
        assert.are.equal(0, KOSyncQueue:count())
    end)

    for _, method in ipairs({ "load", "save" }) do
        it("should finish once and allow retry after a deferred " .. method .. " error", function()
            KOSyncQueue:push({ document = "a", progress = "1" })
            local pending
            local completions = 0
            KOSyncQueue:drain(function(_, callback) pending = callback end, function(sent)
                assert.are.equal(0, sent)
                completions = completions + 1
            end)
            bookkeeping_stub = stub(KOSyncQueue, method, function() error("storage unavailable") end)
            pending(true)
            pending(false)
            assert.are.equal(1, completions)
            assert.is_nil(KOSyncQueue._draining)
            bookkeeping_stub:revert()
            bookkeeping_stub = nil
            assert.are.equal(1, KOSyncQueue:count())
            KOSyncQueue:drain(function(_, callback) callback(true) end)
            assert.are.equal(0, KOSyncQueue:count())
        end)
    end

    it("should retain an upload failure reported by KOSyncClient", function()
        local KOSync = dofile("plugins/kosync.koplugin/main.lua")
        local KOSyncClient = require("KOSyncClient")
        local client = KOSyncClient:new{
            init = function() end,
            client = {
                reset_middlewares = function() end,
                enable = function() end,
                get_progress = function() return { status = 200, body = {} } end,
                update_progress = function() error("503 not expected") end,
            },
        }
        client_stub = stub(KOSyncClient, "new", function() return client end)
        local sync = setmetatable({ settings = {}, path = "plugins/kosync.koplugin" }, { __index = KOSync })
        KOSyncQueue:push({ document = "a", progress = "1" })
        sync:drainQueue()
        assert.are.equal(1, KOSyncQueue:count())
        assert.are.equal("a", KOSyncQueue:load()[1].document)
    end)

    it("should pull progress only after queued uploads complete", function()
        local KOSync = dofile("plugins/kosync.koplugin/main.lua")
        local KOSyncClient = require("KOSyncClient")
        local UIManager = require("ui/uimanager")
        local scheduled, pending
        schedule_stub = stub(UIManager, "scheduleIn", function(_, _, callback) scheduled = callback end)
        client_stub = stub(KOSyncClient, "new", function()
            return {
                get_progress = function(_, _, _, _, callback) callback(true, {}) end,
                update_progress = function(_, username, userkey, document, metadata, progress, percentage, device, device_id, callback)
                    assert.are.equal("user", username)
                    assert.are.equal("key", userkey)
                    assert.are.equal("a", document)
                    pending = callback
                end,
            }
        end)
        local pulls = 0
        local sync = setmetatable({
            settings = { username = "user", userkey = "key" },
            path = "plugins/kosync.koplugin",
            getProgress = function() pulls = pulls + 1 end,
        }, { __index = KOSync })
        KOSyncQueue:push({ document = "a", progress = "1" })
        sync:_onNetworkConnected()
        scheduled()
        assert.are.equal(0, pulls)
        pending(true)
        assert.are.equal(1, pulls)
        assert.are.equal(0, KOSyncQueue:count())

        sync:_onNetworkConnected()
        scheduled()
        assert.are.equal(2, pulls)
    end)

    describe("on book open", function()
        local sync, tick, pending, check

        before_each(function()
            local KOSync = dofile("plugins/kosync.koplugin/main.lua")
            tick, pending, check = nil, nil, nil
            schedule_stub = stub(require("ui/uimanager"), "nextTick", function(_, callback) tick = callback end)
            online_stub = stub(require("ui/network/manager"), "isOnline")
            client_stub = stub(require("KOSyncClient"), "new", function()
                return {
                    get_progress = function(_, _, _, _, callback) check = callback end,
                    update_progress = function(_, _, _, _, _, _, _, _, _, callback)
                        pending = callback
                    end,
                }
            end)
            sync = setmetatable({
                settings = { username = "user", userkey = "key", auto_sync = true },
                path = "plugins/kosync.koplugin",
                ui = { getCurrentPage = function() return 1 end },
                registerEvents = function() end,
                onDispatcherRegisterActions = function() end,
            }, { __index = KOSync })
            stub(sync, "getProgress")
            KOSyncQueue:push({ document = "a", progress = "1", percentage = 0.1, device_id = "local" })
        end)

        it("should pull progress only after queued uploads complete", function()
            online_stub.returns(true)
            sync:onReaderReady()
            tick()
            assert.stub(sync.getProgress).was.called(0)
            check(true, {})
            pending(true)
            assert.stub(sync.getProgress).was.called(1)
            assert.stub(sync.getProgress).was.called_with(sync, true, false)
            assert.are.equal(0, KOSyncQueue:count())
        end)

        it("should pull a newer server record without replaying stale progress", function()
            online_stub.returns(true)
            sync:onReaderReady()
            tick()
            assert.is_nil(pending)
            check(true, { timestamp = os.time() + 60, progress = "7", percentage = 0.7 })
            assert.is_nil(pending)
            assert.are.equal(0, KOSyncQueue:count())
            assert.stub(sync.getProgress).was.called(1)
        end)

        it("should upload a newer queued position even when it is further back", function()
            online_stub.returns(true)
            sync:onReaderReady()
            tick()
            check(true, { timestamp = os.time() - 60, progress = "7", percentage = 0.7 })
            pending(true, 200)
            assert.are.equal(0, KOSyncQueue:count())
            assert.stub(sync.getProgress).was.called(1)
        end)

        it("should preserve further progress on servers without timestamps", function()
            online_stub.returns(true)
            sync:onReaderReady()
            tick()
            check(true, { progress = "7", percentage = 0.7 })
            assert.is_nil(pending)
            assert.are.equal(0, KOSyncQueue:count())
        end)

        it("should retain progress when checking the server fails", function()
            online_stub.returns(true)
            sync:onReaderReady()
            tick()
            check(false)
            assert.is_nil(pending)
            assert.are.equal(1, KOSyncQueue:count())
        end)

        it("should skip entries cleared during the server check", function()
            online_stub.returns(true)
            sync:onReaderReady()
            tick()
            KOSyncQueue:clear()
            check(true, {})
            assert.is_nil(pending)
            assert.stub(sync.getProgress).was.called(1)
        end)

        it("should not push or queue an unchanged position on lifecycle events", function()
            online_stub.returns(false)
            sync:onReaderReady()
            KOSyncQueue:clear()
            stub(sync, "updateProgress")
            sync:_onSuspend()
            sync:_onNetworkDisconnecting()
            sync:_onCloseDocument()
            assert.stub(sync.updateProgress).was.called(0)
            assert.are.equal(0, KOSyncQueue:count())
            sync.page_update_counter = 0
            sync:_onPageUpdate(2)
            online_stub.returns(true)
            sync:_onCloseDocument()
            assert.stub(sync.updateProgress).was.called(1)
        end)

        it("should not push a page change caused by accepting remote progress", function()
            sync.page_update_counter = 0
            sync.ui.document = { info = { has_pages = true } }
            sync.ui.handleEvent = function() sync:_onPageUpdate(7) end
            stub(sync, "updateProgress")
            sync:syncToProgress("7")
            sync:_onSuspend()
            assert.stub(sync.updateProgress).was.called(0)
            assert.are.equal(0, sync.page_update_counter)
        end)

        it("should pull progress without uploading when offline", function()
            online_stub.returns(false)
            sync:onReaderReady()
            tick()
            assert.is_nil(pending)
            assert.stub(sync.getProgress).was.called(1)
            assert.stub(sync.getProgress).was.called_with(sync, true, false)
            assert.are.equal(1, KOSyncQueue:count())
        end)
    end)

    describe("on progress push", function()
        local sync, pending

        local function queued()
            local entries = {}
            for _, entry in ipairs(KOSyncQueue:load()) do
                table.insert(entries, { entry.document, entry.progress })
            end
            return entries
        end

        before_each(function()
            local KOSync = dofile("plugins/kosync.koplugin/main.lua")
            pending = nil
            client_stub = stub(require("KOSyncClient"), "new", function()
                return {
                    update_progress = function(_, _, _, _, _, _, _, _, _, callback)
                        pending = callback
                    end,
                }
            end)
            sync = setmetatable({
                settings = { username = "user", userkey = "key" },
                path = "plugins/kosync.koplugin",
                push_timestamp = -math.huge,
                view = { document = { file = "a.epub" } },
                getDocumentDigest = function() return "a" end,
                getMetadata = function() end,
                getLastProgress = function() return "2" end,
                getLastPercent = function() return 0.5 end,
            }, { __index = KOSync })
            local yesterday = os.time() - 86400
            os.time = function() return yesterday end -- luacheck: ignore
            KOSyncQueue:push({ document = "a", progress = "1" })
            os.time = orig_time -- luacheck: ignore
            KOSyncQueue:push({ document = "b", progress = "1" })
        end)

        it("should drop queued progress of the document before the push", function()
            sync:updateProgress()
            assert.are.same({ { "b", "1" } }, queued())
            pending(true, 200)
            assert.are.same({ { "b", "1" } }, queued())
        end)

        it("should queue only the current progress after a failed push", function()
            sync:updateProgress()
            pending(false, 503)
            assert.are.same({ { "b", "1" }, { "a", "2" } }, queued())
        end)
    end)

    it("should remove all queued progress for a document", function()
        local yesterday = os.time() - 86400
        os.time = function() return yesterday end -- luacheck: ignore
        KOSyncQueue:push({ document = "a", progress = "1" })
        os.time = orig_time -- luacheck: ignore
        KOSyncQueue:push({ document = "a", progress = "2" })
        KOSyncQueue:push({ document = "b", progress = "3" })
        KOSyncQueue:remove("a")
        local queue = KOSyncQueue:load()
        assert.are.equal(1, #queue)
        assert.are.equal("b", queue[1].document)
    end)

    it("should clear the queue", function()
        KOSyncQueue:push({ document = "a", progress = "1", percentage = 0.1, device = "D", device_id = "d1" })
        KOSyncQueue:clear()
        assert.are.equal(0, KOSyncQueue:count())
    end)

    it("should respect the hard cap", function()
        for i = 1, 210 do
            -- Different documents to avoid dedup
            KOSyncQueue:push({
                document = "book_" .. i,
                progress = tostring(i),
                percentage = i / 210,
                device = "D",
                device_id = "d1",
            })
        end
        assert.is_true(KOSyncQueue:count() <= 200)
    end)
end)
