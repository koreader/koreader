describe("khomestore eBooks.com placeholder", function()
    local NOT_CONNECTED = "The eBooks.com store isn't connected yet."
    -- Anything that could reach the network from Lua in KOReader.
    local NETWORK_MODULES = {
        "socket", "ssl", "http", "https", "ltn12", "mime", "curl", "luasec",
        "httpclient", "ui/network", "socketutil", "ffi/zeromq", "turbo", "copas",
    }
    local EbooksCom, Store
    local loaded_before

    local function isNetworkModule(name)
        name = name:lower()
        for __, needle in ipairs(NETWORK_MODULES) do
            if name == needle or name:find(needle, 1, true) then return true end
        end
        return false
    end

    local function readSource()
        local f = assert(io.open("plugins/khomestore.koplugin/khomestore_ebookscom.lua", "r"))
        local text = f:read("*a")
        f:close()
        return text
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/khomestore.koplugin/?.lua;" .. package.path
        -- Start from a clean slate so the stub's own requires are what we measure.
        package.loaded["khomestore_ebookscom"] = nil
        loaded_before = {}
        for name in pairs(package.loaded) do
            loaded_before[name] = true
        end
        EbooksCom = require("khomestore_ebookscom")
    end)

    it("offers nothing", function()
        local stub = EbooksCom:new()
        local caps = stub:capabilities()
        local names = {}
        for name, enabled in pairs(caps) do
            assert.is_false(enabled, name)
            table.insert(names, name)
        end
        table.sort(names)
        assert.are.same({ "browse", "download", "library", "purchase_handoff", "search", "sign_in" }, names)
        assert.is_false(stub.connected)
    end)

    it("answers every call with 'not connected yet', at once", function()
        local stub = EbooksCom:new()
        local calls = {
            home = function(cb) stub:home(cb) end,
            categories = function(cb) stub:categories(cb) end,
            browse = function(cb) stub:browse("fiction", 1, cb) end,
            search = function(cb) stub:search("anything", 1, cb) end,
            book = function(cb) stub:book("123", cb) end,
            purchaseHandoff = function(cb) stub:purchaseHandoff({ id = "123" }, cb) end,
            signIn = function(cb) stub:signIn({ email = "a@example.com", password = "x" }, cb) end,
            library = function(cb) stub:library(cb) end,
            download = function(cb) stub:download({ book = { id = "123" }, format = "EPUB", filename = "x.part" }, "/tmp", nil, cb) end,
        }
        for name, fn in pairs(calls) do
            local count, result, err = 0
            fn(function(r, e)
                count = count + 1
                result, err = r, e
            end)
            assert.are.equal(1, count, name)
            assert.is_nil(result, name)
            assert.are.equal(NOT_CONNECTED, err, name)
        end
        assert.is_false(stub:restoreSession({ token = "x" }))
        assert.has_no.errors(function() stub:signOut() end)
    end)

    it("loads no network module, when required or when used", function()
        local stub = EbooksCom:new()
        local function noop() end
        stub:home(noop)
        stub:search("anything", 1, noop)
        stub:signIn({ email = "a@example.com", password = "x" }, noop)
        stub:library(noop)
        stub:download({}, "/tmp", nil, noop)
        local new = {}
        for name in pairs(package.loaded) do
            if not loaded_before[name] then
                table.insert(new, name)
                assert.is_false(isNetworkModule(name), "the stub loaded " .. name)
            end
        end
        table.sort(new)
        -- All it needs is the interface it implements.
        for __, name in ipairs(new) do
            assert.is_truthy(name == "khomestore_ebookscom" or name == "khomestore_provider"
                or name == "gettext" or name == "ffi/util", "unexpected module " .. name)
        end
    end)

    it("has no network code and no addresses in its source", function()
        local source = readSource()
        -- Look at the code only: the header comment explains the rules in words.
        local code = source:gsub("%-%-%[%[.-%]%]", ""):gsub("%-%-[^\n]*", "")
        local requires = {}
        for name in code:gmatch("require%s*%(?%s*[\"']([^\"']+)[\"']") do
            table.insert(requires, name)
            assert.is_false(isNetworkModule(name), "the stub requires " .. name)
        end
        table.sort(requires)
        assert.are.same({ "gettext", "khomestore_provider" }, requires)
        assert.is_nil(code:find("://", 1, true))
        assert.is_nil(code:lower():find("ebooks%.com/"))
        assert.is_nil(code:find("io.popen", 1, true))
        assert.is_nil(code:find("os.execute", 1, true))
        assert.is_nil(code:find("ffi", 1, true))
        -- Nor anywhere in the file, comment included.
        assert.is_nil(source:find("https?://"))
    end)

    it("explains the rules for a real implementation", function()
        local source = readSource()
        for __, phrase in ipairs{ "approved", "DRM", "affiliate", "sha256", "card details" } do
            assert.is_truthy(source:find(phrase, 1, true), phrase)
        end
    end)

    it("shows nothing and sells nothing through the facade", function()
        Store = require("khomestore_store")
        local store = Store:new{ provider = "ebookscom" }
        assert.are.equal("ebookscom", store:providerId())
        local function get(fn)
            local result, err
            fn(function(r, e) result, err = r, e end)
            return result, err
        end
        local calls = {
            function(cb) store:sections(cb) end,
            function(cb) store:categories(cb) end,
            function(cb) store:browse("fiction", 1, cb) end,
            function(cb) store:search("anything", 1, cb) end,
            function(cb) store:book("123", cb) end,
            function(cb) store:buyLink({ id = "123" }, cb) end,
            function(cb) store:signIn({ email = "a@example.com", password = "x" }, cb) end,
            function(cb) store:myBooks(cb) end,
            function(cb) store:download({ id = "123" }, nil, cb) end,
        }
        for i, fn in ipairs(calls) do
            local result, err = get(fn)
            assert.is_nil(result, "call " .. i)
            assert.are.equal(NOT_CONNECTED, err, "call " .. i)
        end
        assert.is_false(store:isSignedIn())
    end)
end)
