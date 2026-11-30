local CheckButton = require("ui/widget/checkbutton")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local DocumentRegistry = require("document/documentregistry")
local InfoMessage = require("ui/widget/infomessage")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local PathChooser = require("ui/widget/pathchooser")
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

local function filled(v)
    return v ~= nil and v ~= ""
end

-- Placeholders ("") left by the dialog count as missing.
function S3Api.isComplete(server)
    return filled(server.bucket) and (server.anonymous == true
        or (filled(server.access_key) and filled(server.secret_key))) or false
end

-- Performs a signed request on object `key` ("" for the bucket itself).
-- `opts`: query (table), source, sink, headers. Returns code, headers, status.
function S3Api.request(server, method, key, opts)
    if not S3Api.isComplete(server) then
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

-- Only Name, Endpoint and Path-style are set in the on-device dialog (it must fit above the keyboard);
-- the rest is saved as "" placeholders in settings/cloudstorage.lua (cs_servers entry) and filled in either by
--  * Server settings -> Import settings: pick a settings file anywhere (deletion offered after saving;
--    Create template writes a pre-filled s3.txt to start from), or
--  * editing settings/cloudstorage.lua while Cloud storage is closed (it flushes its settings on close).
-- Import file format: one "key = value" per line, spaces around "=" optional, lines without "=" (e.g. # comments)
-- ignored. Missing keys keep their current value; booleans accept true/yes/1, anything else is false.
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
S3.SETTINGS_FILE = DataStorage:getSettingsDir() .. "/cloudstorage.lua"

-- Settings-file template, pre-filled with `item`'s values except the secret (never written out).
function S3Api.templateText(item)
    item = item or {}
    local function v(x) return x ~= nil and tostring(x) or "" end
    return table.concat({
        "# KOReader S3 settings: fill in, then use Server settings -> Import settings (empty values are kept as is)",
        "name = " .. v(item.name),
        "endpoint = " .. v(item.address),
        "region = " .. v(item.region),
        "bucket = " .. v(item.bucket),
        "access_key = " .. v(item.access_key),
        "secret_key = ",
        "folder = " .. v(item.url),
        "path_style = " .. tostring(item.path_style == true),
        "anonymous = " .. tostring(item.anonymous == true),
        "",
    }, "\n")
end

function S3Api.readConfigFile(path)
    local f = io.open(path, "r")
    if not f then return end
    local conf = {}
    for line in f:lines() do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k then conf[k:lower()] = v end
    end
    f:close()
    local function bool(v)
        if v == nil then return nil end
        v = v:lower()
        return v == "true" or v == "yes" or v == "1"
    end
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
    if not S3Api.isComplete(S3.server()) then
        UIManager:show(InfoMessage:new{
            text = ffiUtil.template(_("S3 settings are incomplete.\nUse Server settings → Import settings, or edit\n%1\nwhile Cloud storage is closed."), S3.SETTINGS_FILE),
        })
        return
    end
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

local STRING_KEYS = { "address", "region", "bucket", "access_key", "secret_key", "url" }

-- Fill "" placeholders so every key shows up in settings/cloudstorage.lua, and tidy paths.
function S3Api.normalize(item)
    for _, k in ipairs(STRING_KEYS) do
        item[k] = util.trim(item[k] or "")
    end
    item.anonymous = item.anonymous == true
    item.address = item.address:gsub("/+$", "")
    if item.url ~= "" then
        item.url = ("/" .. item.url):gsub("^/+", "/"):gsub("/+$", "")
    end
    return item
end

-- `imported`/`imported_path`: values read from a settings file chosen with Import settings, applied on Save.
function S3.config(server_idx, caller_callback, imported, imported_path)
    local text_info = ffiUtil.template(_([[Only the name, endpoint and path-style are set here. Fill in the other settings in one of two ways:

1. Create template writes s3.txt to a folder you choose (pre-filled, secret left empty). Fill it in, then use Import settings. The file contains:
name = My S3
endpoint = https://s3.example.com
region = us-east-1
bucket = books
access_key = AKIA…
secret_key = …
folder = /books
path_style = true
anonymous = false
You will be asked whether to delete the file after saving, as it contains your secret key.

2. Save, then edit this server's entry (placeholders) in
%1
while Cloud storage is closed.

Endpoint: empty for Amazon S3. Path-style (https://endpoint/bucket/key) is needed by most self-hosted servers. Region: empty means us-east-1, "auto" for Cloudflare R2. Anonymous: unsigned requests, public buckets only. The device clock must be correct.]]), S3.SETTINGS_FILE)
    local item = server_idx and S3.base.servers[server_idx] or { type = S3.type }
    imported = imported or {}
    local path_style = imported.path_style
    if path_style == nil then path_style = item.path_style end
    -- dialog fields: name, endpoint (imported values win, unless empty)
    local field_keys = { "name", "address" }
    local initial = {}
    for i, k in ipairs(field_keys) do
        initial[i] = filled(imported[k]) and imported[k] or item[k] or ""
    end
    local settings_dialog, check_button_path_style
    settings_dialog = MultiInputDialog:new{
        title = _("S3 server settings"),
        fields = {
            { text = initial[1], hint = _("Name") },
            { text = initial[2], hint = _("Endpoint (empty for Amazon S3)") },
        },
        buttons = {
            {
                {
                    text = _("Create template"),
                    callback = function()
                        UIManager:show(PathChooser:new{
                            modal = true, -- open over the keyboard
                            select_file = false,
                            select_directory = true,
                            path = DataStorage:getDataDir(),
                            onConfirm = function(dir)
                                local path = dir:gsub("/+$", "") .. "/s3.txt"
                                local text
                                if lfs.attributes(path, "mode") then
                                    text = ffiUtil.template(_("%1 already exists, not overwritten."), path)
                                else
                                    local f = io.open(path, "w")
                                    if f then
                                        f:write(S3Api.templateText(item))
                                        f:close()
                                        text = ffiUtil.template(_("Template written to %1\nFill it in, then use Import settings."), path)
                                    else
                                        text = ffiUtil.template(_("Could not write %1"), path)
                                    end
                                end
                                UIManager:show(InfoMessage:new{ text = text })
                            end,
                        })
                    end,
                },
                {
                    text = _("Import settings"),
                    callback = function()
                        UIManager:show(PathChooser:new{
                            modal = true, -- open over the keyboard
                            select_file = true,
                            select_directory = false,
                            path = DataStorage:getDataDir(),
                            onConfirm = function(path)
                                local conf = S3Api.readConfigFile(path)
                                if not conf then
                                    UIManager:show(InfoMessage:new{
                                        text = ffiUtil.template(_("Could not read %1"), path),
                                    })
                                    return
                                end
                                UIManager:close(settings_dialog)
                                -- keep fields the user edited before importing; untouched ones take the file's value
                                local fields = settings_dialog:getFields()
                                for i, k in ipairs(field_keys) do
                                    local typed = util.trim(fields[i])
                                    if typed ~= initial[i] or not filled(conf[k]) then conf[k] = typed end
                                end
                                if conf.path_style == nil then conf.path_style = check_button_path_style.checked end
                                S3.config(server_idx, caller_callback, conf, path)
                            end,
                        })
                    end,
                },
            },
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
                        local name = util.trim(fields[1])
                        item.path_style = check_button_path_style.checked
                        for _, k in ipairs(STRING_KEYS) do
                            -- empty values in the file (e.g. a template's blank secret) keep the current one
                            if filled(imported[k]) then item[k] = imported[k] end
                        end
                        item.name = name ~= "" and name or "S3"
                        item.address = util.trim(fields[2]) -- the dialog field is authoritative (may clear it)
                        if imported.anonymous ~= nil then item.anonymous = imported.anonymous end
                        S3Api.normalize(item)
                        UIManager:close(settings_dialog)
                        caller_callback(item)
                        if imported_path then
                            UIManager:show(ConfirmBox:new{
                                text = ffiUtil.template(_("Delete %1?\nIt contains your secret key in plain text."), imported_path),
                                ok_text = _("Delete"),
                                ok_callback = function()
                                    os.remove(imported_path)
                                end,
                            })
                        end
                    end,
                },
            },
        },
    }
    check_button_path_style = CheckButton:new{
        text = _("Path-style endpoint"),
        checked = path_style,
        parent = settings_dialog,
    }
    settings_dialog:addWidget(check_button_path_style)
    UIManager:show(settings_dialog)
    settings_dialog:onShowKeyboard()
end

return S3
