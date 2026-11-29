local CheckButton = require("ui/widget/checkbutton")
local DataStorage = require("datastorage")
local DocumentRegistry = require("document/documentregistry")
local InfoMessage = require("ui/widget/infomessage")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local datetime = require("datetime")
local ffiUtil = require("ffi/util")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ltn12 = require("ltn12")
local sha2 = require("ffi/sha2")
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")
local _ = require("gettext")

local S3 = {
    name = _("S3"),
    type = "s3",
    base = nil, -- CloudStorage self, will be filled in Cloud:onShowCloudStorageList()
}

local S3Api = {}
S3.api = S3Api -- exposed for unit tests

-- Uploads are streamed, so the body is not hashed (allowed by S3 and compatibles, over HTTPS anyway).
local PAYLOAD_HASH = "UNSIGNED-PAYLOAD"

-- RFC 3986 encoding as required by SigV4: only A-Za-z0-9-._~ are left alone.
function S3Api.uriEncode(s, keep_slash)
    local pattern = keep_slash and "[^%w%-%._~/]" or "[^%w%-%._~]"
    return (s:gsub(pattern, function(c) return string.format("%%%02X", c:byte()) end))
end

-- "/books/sub/" -> "books/sub"
function S3Api.toKey(path)
    local key = (path or ""):gsub("^/+", ""):gsub("/+$", "") -- gsub also returns a count; keep the string only
    return key
end

function S3Api.hmac(key, msg)
    return sha2.hex_to_bin(sha2.hmac(sha2.sha256, key, msg))
end

-- Returns the Authorization header value (AWS Signature Version 4).
-- `uri` and `query` must already be encoded exactly as they will be sent.
function S3Api.sign(method, host, uri, query, amz_date, region, access_key, secret_key)
    local date = amz_date:sub(1, 8)
    local signed_headers = "host;x-amz-content-sha256;x-amz-date"
    local canonical_request = table.concat({
        method,
        uri,
        query,
        "host:" .. host,
        "x-amz-content-sha256:" .. PAYLOAD_HASH,
        "x-amz-date:" .. amz_date,
        "",
        signed_headers,
        PAYLOAD_HASH,
    }, "\n")
    local scope = date .. "/" .. region .. "/s3/aws4_request"
    local string_to_sign = "AWS4-HMAC-SHA256\n" .. amz_date .. "\n" .. scope .. "\n" .. sha2.sha256(canonical_request)
    local k = S3Api.hmac("AWS4" .. secret_key, date)
    k = S3Api.hmac(k, region)
    k = S3Api.hmac(k, "s3")
    k = S3Api.hmac(k, "aws4_request")
    local signature = sha2.hmac(sha2.sha256, k, string_to_sign)
    return string.format("AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s",
        access_key, scope, signed_headers, signature)
end

-- Known SigV4 vector (computed independently with Python's hmac/hashlib), to check the crypto on-device.
function S3Api.selfTest()
    local auth = S3Api.sign("GET", "examplebucket.s3.amazonaws.com", "/my%20book%2B1.epub",
        "delimiter=%2F&list-type=2&prefix=books%2F", "20130524T000000Z", "us-east-1",
        "AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
    return auth:match("Signature=(%x+)") == "572c8e8d67db39d797ecb6e7c67bcb4cd4a24214d59e5a0dc1a84aff012157cc"
end

-- Performs a signed request on object `key` ("" for the bucket itself).
-- `opts`: query (table), source, sink, headers. Returns code, headers, status.
function S3Api.request(server, method, key, opts)
    if not (server.bucket and (server.anonymous or (server.access_key and server.secret_key))) then
        logger.warn("S3Api: server settings not available")
        return nil, nil, "no server settings"
    end
    opts = opts or {}
    local region = (server.region or "") ~= "" and server.region or "us-east-1"
    local endpoint = (server.address or "") ~= "" and server.address or ("https://s3." .. region .. ".amazonaws.com")
    if not endpoint:match("^https?://") then
        endpoint = "https://" .. endpoint
    end
    local scheme, authority = endpoint:match("^(https?)://([^/]+)")
    local host, path
    if server.path_style then
        host = authority
        path = "/" .. server.bucket .. "/" .. key
    else
        host = server.bucket .. "." .. authority
        path = "/" .. key
    end
    local uri = S3Api.uriEncode(path, true)

    local params = {}
    for k, v in pairs(opts.query or {}) do
        table.insert(params, S3Api.uriEncode(k) .. "=" .. S3Api.uriEncode(v))
    end
    table.sort(params)
    local query = table.concat(params, "&")

    local amz_date = os.date("!%Y%m%dT%H%M%SZ")
    local headers = opts.headers or {}
    headers["host"] = host
    -- Anonymous: no signature at all, only works if the bucket policy allows public access.
    if not server.anonymous then
        headers["x-amz-date"] = amz_date
        headers["x-amz-content-sha256"] = PAYLOAD_HASH
        headers["authorization"] = S3Api.sign(method, host, uri, query, amz_date, region,
            server.access_key, server.secret_key)
    end

    local full_uri = query ~= "" and (uri .. "?" .. query) or uri
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local code, resp_headers, status = socket.skip(1, http.request{
        url     = scheme .. "://" .. host .. full_uri,
        uri     = full_uri, -- send exactly what was signed, luasocket would re-escape the path otherwise
        method  = method,
        headers = headers,
        source  = opts.source,
        sink    = opts.sink,
    })
    socketutil:reset_timeout()
    if code == 403 then
        -- signing inputs (no secret) to diagnose SignatureDoesNotMatch / clock skew
        logger.warn("S3Api: 403 for", method, scheme .. "://" .. host .. full_uri, "region:", region,
            "x-amz-date:", amz_date, "device local time:", os.date("%Y-%m-%d %H:%M:%S"),
            "anonymous:", server.anonymous and true or false,
            "access key:", server.access_key, "secret length:", server.secret_key and #server.secret_key,
            -- short hash prefix: compare against the real secret without revealing it
            "secret sha256 prefix:", server.secret_key and sha2.sha256(server.secret_key):sub(1, 8),
            "sign self-test:", S3Api.selfTest() and "pass" or "FAIL")
    end
    return code, resp_headers, status
end

local function isSuccess(code)
    return type(code) == "number" and code >= 200 and code <= 299
end

local function xmlValue(s, tag)
    local v = s:match("<" .. tag .. ">(.-)</" .. tag .. ">")
    return v and util.htmlEntitiesToUtf8(v)
end

function S3Api.listFolder(server, folder_path, include_folders)
    local prefix = S3Api.toKey(folder_path)
    if prefix ~= "" then prefix = prefix .. "/" end
    local show_unsupported = G_reader_settings:isTrue("show_unsupported")
    local item_list = {}
    local token
    repeat
        local sink = {}
        local query = { ["list-type"] = "2", prefix = prefix, delimiter = "/", ["continuation-token"] = token }
        local code, _, status = S3Api.request(server, "GET", "", { query = query, sink = ltn12.sink.table(sink) })
        local res = table.concat(sink)
        if not isSuccess(code) then
            logger.warn("S3Api:listFolder: Request failed:", status or code, res)
            return
        end
        if include_folders then
            for p in res:gmatch("<CommonPrefixes>(.-)</CommonPrefixes>") do
                local name = xmlValue(p, "Prefix"):sub(#prefix + 1):gsub("/$", "")
                table.insert(item_list, {
                    is_folder = true,
                    text = name .. "/",
                    url = "/" .. prefix .. name,
                })
            end
        end
        for c in res:gmatch("<Contents>(.-)</Contents>") do
            local key = xmlValue(c, "Key")
            local name = key:sub(#prefix + 1)
            -- skip the folder marker object itself
            if name ~= "" and not name:find("/") and (show_unsupported or DocumentRegistry:hasProvider(name)) then
                local file_size = tonumber(xmlValue(c, "Size"))
                local modification, suffix, mandatory
                if include_folders then
                    local modified = xmlValue(c, "LastModified")
                    modification = modified and datetime.stringISO8601ToSeconds(modified)
                    suffix = util.getFileNameSuffix(name)
                    mandatory = util.getFriendlySize(file_size)
                end
                table.insert(item_list, {
                    is_file = true,
                    text = name,
                    url = "/" .. key,
                    filesize = file_size,
                    modification = modification,
                    suffix = suffix,
                    mandatory = mandatory,
                })
            end
        end
        token = res:find("<IsTruncated>true</IsTruncated>") and xmlValue(res, "NextContinuationToken")
    until not token
    return item_list
end

function S3Api.downloadFile(server, key, local_path, progress_callback)
    logger.dbg("S3Api: downloading file:", key)
    local handle = ltn12.sink.file(io.open(local_path, "w"))
    if progress_callback then
        handle = socketutil.chainSinkWithProgressCallback(handle, progress_callback)
    end
    local code, headers, status = S3Api.request(server, "GET", key, { sink = handle })
    if code ~= 200 then
        logger.warn("S3Api: cannot download file:", status or code)
    end
    return code, headers and headers.etag
end

function S3Api.uploadFile(server, key, local_path, progress_callback)
    local handle = ltn12.source.file(io.open(local_path, "rb"))
    if progress_callback then
        handle = socketutil.chainSourceWithProgressCallback(handle, progress_callback)
    end
    local code, _, status = S3Api.request(server, "PUT", key, {
        source = handle,
        headers = { ["content-length"] = lfs.attributes(local_path, "size") },
    })
    if isSuccess(code) then
        return 200
    end
    logger.warn("S3Api: cannot upload file:", status or code)
    return code
end

-- Settings file, so nothing has to be typed on the device. Deleted after a successful save.
-- Location: <KOReader data dir>/s3.txt (koreader/s3.txt on Kindle/Kobo).
-- Format: one "key = value" per line, spaces around "=" optional, lines without "=" (e.g. # comments) ignored.
-- Missing keys leave the field empty; booleans accept true/yes/1, anything else is false.
--
--   # KOReader S3 settings
--   name = My S3                          -- label in the server list
--   endpoint = https://s3.example.com     -- empty for Amazon S3
--   region = us-east-1                    -- empty = us-east-1, "auto" for Cloudflare R2
--   bucket = books
--   access_key = AKIA…
--   secret_key = …
--   folder = /books                       -- start folder, empty = bucket root
--   path_style = true                     -- https://endpoint/bucket/key (most self-hosted servers)
--   anonymous = false                     -- unsigned requests, public buckets only
--
-- (The "--" notes above are for this comment only: in the file, everything after "=" is the value.)
S3.CONFIG_FILE = DataStorage:getDataDir() .. "/s3.txt"

function S3Api.readConfigFile(path)
    local f = io.open(path, "r")
    if not f then return end
    local conf = {}
    for line in f:lines() do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k then conf[k:lower()] = v end
    end
    f:close()
    local function bool(v) return v ~= nil and (v:lower() == "true" or v:lower() == "yes" or v == "1") end
    return {
        name       = conf.name,
        address    = conf.endpoint,
        region     = conf.region,
        bucket     = conf.bucket,
        access_key = conf.access_key,
        secret_key = conf.secret_key,
        url        = conf.folder,
        path_style = bool(conf.path_style),
        anonymous  = bool(conf.anonymous),
    }
end

-- S3

-- `base` is the CloudStorage widget when browsing/syncing (server set by initServer),
-- or a copy of the server itself when uploading from the file manager.
function S3.server()
    local base = S3.base
    return base.server or (base.servers and base.server_idx and base.servers[base.server_idx]) or base
end

function S3.run(caller_callback)
    if NetworkMgr:willRerunWhenConnected(function() S3.run(caller_callback) end) then
        return
    end
    return caller_callback()
end

function S3.listFolder(url, include_folders)
    return S3Api.listFolder(S3.server(), url, include_folders)
end

function S3.downloadFile(url, local_path, progress_callback)
    return S3Api.downloadFile(S3.server(), S3Api.toKey(url), local_path, progress_callback)
end

-- etag/overwrite are ignored: S3 PUT always overwrites.
function S3.uploadFile(url, local_path, etag, overwrite, progress_callback)
    local key = S3Api.toKey(S3Api.toKey(url) .. "/" .. ffiUtil.basename(local_path))
    return S3Api.uploadFile(S3.server(), key, local_path, progress_callback)
end

function S3.deleteFile(url)
    local code, _, status = S3Api.request(S3.server(), "DELETE", S3Api.toKey(url))
    if isSuccess(code) then return true end
    logger.warn("S3Api: cannot delete file:", status or code)
end

-- S3 has no folders: an empty "name/" object makes one show up in listings.
function S3.createFolder(url, folder_name)
    local key = S3Api.toKey(S3Api.toKey(url) .. "/" .. folder_name) .. "/"
    local code, _, status = S3Api.request(S3.server(), "PUT", key, { headers = { ["content-length"] = 0 } })
    if isSuccess(code) then return true end
    logger.warn("S3Api: cannot create folder:", status or code)
end

-- `imported`: values read from S3.CONFIG_FILE, pre-filled in the dialog.
function S3.config(server_idx, caller_callback, imported)
    local text_info = _([[Leave the endpoint empty for Amazon S3.
For S3-compatible storage (MinIO, Cloudflare R2, Backblaze B2, Wasabi…), enter its endpoint, for example https://minio.example.com:9000

Path-style puts the bucket in the path (https://endpoint/bucket/key) instead of the host name (https://bucket.endpoint/key). Most self-hosted servers need it, as do bucket names containing dots.

Region defaults to us-east-1 (use "auto" for Cloudflare R2).
The device clock must be correct, or requests will be rejected.

Advanced: anonymous access sends requests without a signature (keys are ignored). It only works if the bucket policy allows public access — anyone could then read (or write) it.

Import from file: instead of typing, put a text file at
%1
containing:
name = My S3
endpoint = https://s3.example.com
region = us-east-1
bucket = books
access_key = AKIA…
secret_key = …
folder = /books
path_style = true
The file is deleted once the settings are saved.]])
    text_info = ffiUtil.template(text_info, S3.CONFIG_FILE)
    local item = server_idx and S3.base.servers[server_idx] or { type = S3.type }
    local values = imported or item
    local settings_dialog, check_button_path_style, check_button_anonymous
    settings_dialog = MultiInputDialog:new{
        title = _("S3 server settings"),
        fields = {
            { text = values.name, hint = _("Name") },
            { text = values.address, hint = _("Endpoint (empty for Amazon S3)") },
            { text = values.region, hint = _("Region, for example us-east-1") },
            { text = values.bucket, hint = _("Bucket") },
            { text = values.access_key, hint = _("Access key ID") },
            { text = values.secret_key, text_type = "password", hint = _("Secret access key") },
            { text = values.url, hint = _("Start folder, for example /books") },
        },
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(settings_dialog)
                    end,
                },
                {
                    text = _("Info"),
                    callback = function()
                        UIManager:show(InfoMessage:new{ text = text_info })
                    end,
                },
                {
                    text = _("Save"),
                    callback = function()
                        local fields = settings_dialog:getFields()
                        -- stray spaces/newlines are invisible in the password field and break the signature
                        for i = 2, #fields do
                            fields[i] = util.trim(fields[i])
                        end
                        local anonymous = check_button_anonymous.checked
                        if fields[4] == "" or (not anonymous and (fields[5] == "" or fields[6] == "")) then
                            UIManager:show(InfoMessage:new{ text = _("Bucket, access key ID and secret access key are required.") })
                            return
                        end
                        -- make sure the start folder is a valid path
                        if fields[7] ~= "" then
                            if not fields[7]:match("^/") then
                                fields[7] = "/" .. fields[7]
                            end
                            fields[7] = fields[7]:gsub("/$", "")
                        end
                        item.name       = fields[1]
                        item.address    = fields[2]:gsub("/+$", "")
                        item.region     = fields[3]
                        item.bucket     = fields[4]
                        item.access_key = fields[5]
                        item.secret_key = fields[6]
                        item.url        = fields[7]
                        item.path_style = check_button_path_style.checked
                        item.anonymous  = anonymous
                        UIManager:close(settings_dialog)
                        if imported then
                            os.remove(S3.CONFIG_FILE) -- don't leave the secret lying around in plain text
                        end
                        caller_callback(item)
                    end,
                },
            },
            {
                {
                    text = _("Import from file"),
                    callback = function()
                        local conf = S3Api.readConfigFile(S3.CONFIG_FILE)
                        if not conf then
                            UIManager:show(InfoMessage:new{
                                text = ffiUtil.template(_("Could not read %1\nSee Info for the file format."), S3.CONFIG_FILE),
                            })
                            return
                        end
                        UIManager:close(settings_dialog)
                        S3.config(server_idx, caller_callback, conf)
                    end,
                },
            },
        },
    }
    check_button_path_style = CheckButton:new{
        text = _("Path-style endpoint"),
        checked = values.path_style,
        parent = settings_dialog,
    }
    settings_dialog:addWidget(check_button_path_style)
    check_button_anonymous = CheckButton:new{
        text = _("Advanced: anonymous access (unsigned, public buckets only)"),
        checked = values.anonymous,
        parent = settings_dialog,
    }
    settings_dialog:addWidget(check_button_anonymous)
    UIManager:show(settings_dialog)
    settings_dialog:onShowKeyboard()
end

return S3
