describe("CloudStorage S3 provider", function()
    local S3Api

    setup(function()
        require("commonrequire")
        S3Api = dofile("plugins/cloudstorage.koplugin/providers/s3.lua").api
    end)

    it("should encode keys per RFC 3986", function()
        assert.are.same("my%20book%2B1.epub", S3Api.uriEncode("my book+1.epub"))
        assert.are.same("/a/b~c.epub", S3Api.uriEncode("/a/b~c.epub", true))
        assert.are.same("books%2F", S3Api.uriEncode("books/"))
    end)

    it("should map paths to keys", function()
        assert.are.same("books/sub", S3Api.toKey("/books/sub/"))
        assert.are.same("", S3Api.toKey("/"))
        assert.are.same("", S3Api.toKey(nil))
        -- single return value: a trailing gsub count used to leak into request()'s opts on delete
        assert.are.same(1, select("#", S3Api.toKey("/a/b")))
    end)

    it("should produce a valid SigV4 signature", function()
        -- reference value computed independently with Python's hmac/hashlib
        local auth = S3Api.sign("GET", "examplebucket.s3.amazonaws.com", "/my%20book%2B1.epub",
            "delimiter=%2F&list-type=2&prefix=books%2F", "20130524T000000Z", "us-east-1",
            "AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
        assert.are.same("AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, "
            .. "SignedHeaders=host;x-amz-content-sha256;x-amz-date, "
            .. "Signature=572c8e8d67db39d797ecb6e7c67bcb4cd4a24214d59e5a0dc1a84aff012157cc", auth)
    end)

    it("should read a settings file", function()
        local path = os.tmpname()
        local f = io.open(path, "w")
        f:write("# comment\nname = My S3\n  endpoint=https://s3.example.com/  \nbucket = books\n"
            .. "access_key = AK\nsecret_key = a=b c\npath_style = yes\n")
        f:close()
        local conf = S3Api.readConfigFile(path)
        os.remove(path)
        assert.are.same("My S3", conf.name)
        assert.are.same("https://s3.example.com/", conf.address)
        assert.are.same("a=b c", conf.secret_key)
        assert.is_true(conf.path_style)
        assert.is_nil(conf.anonymous) -- missing keys stay nil, so they don't overwrite current values
        assert.is_nil(conf.region)
        assert.is_nil(S3Api.readConfigFile(path))
    end)

    it("should treat placeholders as incomplete", function()
        local item = S3Api.normalize({ name = "x" })
        assert.are.same("", item.secret_key)
        assert.is_false(item.anonymous)
        assert.is_false(S3Api.isComplete(item))
        assert.is_true(S3Api.isComplete({ bucket = "b", access_key = "k", secret_key = "s" }))
        assert.is_true(S3Api.isComplete({ bucket = "b", anonymous = true }))
        assert.is_false(S3Api.isComplete({ bucket = "", anonymous = true }))
    end)

    it("should normalize paths", function()
        local item = S3Api.normalize({ address = " https://s3.example.com// ", url = "books/" })
        assert.are.same("https://s3.example.com", item.address)
        assert.are.same("/books", item.url)
        assert.are.same("", S3Api.normalize({ url = "/" }).url)
    end)

    it("should write a template that reads back", function()
        local item = { name = "My S3", address = "https://s3.example.com", bucket = "b",
            access_key = "AK", secret_key = "SECRET", url = "/books", path_style = true }
        local text = S3Api.templateText(item)
        assert.is_nil(text:find("SECRET", 1, true)) -- the secret is never written out
        local path = os.tmpname()
        local f = io.open(path, "w")
        f:write(text)
        f:close()
        local conf = S3Api.readConfigFile(path)
        os.remove(path)
        assert.are.same("My S3", conf.name)
        assert.are.same("https://s3.example.com", conf.address)
        assert.are.same("/books", conf.url)
        assert.are.same("", conf.secret_key)
        assert.is_true(conf.path_style)
        assert.is_false(conf.anonymous)
    end)
end)
