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
end)
