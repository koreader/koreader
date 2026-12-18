--[[--
This module contains miscellaneous helper functions specific to our usage of LuaSocket/LuaSec.
]]

local Device = require("device")
local Version = require("version")
local http = require("socket.http")
local https = require("ssl.https")
local ltn12 = require("ltn12")
local socket = require("socket")
local ssl = require("ssl")
local socketurl = require("socket.url")
local mime = require("mime")
local ffiUtil = require("ffi/util")
local T = ffiUtil.template

local socketutil = {
    -- Init to the default LuaSocket/LuaSec values
    block_timeout = 60,
    total_timeout = -1,
}

--- Builds a sensible UserAgent that fits Wikipedia's UA policy <https://foundation.wikimedia.org/wiki/Policy:Wikimedia_Foundation_User-Agent_Policy>
local socket_ua = http.USERAGENT
socketutil.USER_AGENT = T("KOReader/%1 (%2; %3; %4; https://github.com/koreader/koreader) %5",
    Version:getShortVersion(), Device.model, jit.os, jit.arch, socket_ua:gsub(" ", "/"))
-- Monkey-patch it in LuaSocket, as it already takes care of inserting the appropriate header to its requests.
http.USERAGENT = socketutil.USER_AGENT

--- Common timeout values
-- Large content
socketutil.LARGE_BLOCK_TIMEOUT = 10
socketutil.LARGE_TOTAL_TIMEOUT = 30
-- File downloads
socketutil.FILE_BLOCK_TIMEOUT = 15
socketutil.FILE_TOTAL_TIMEOUT = 60
-- Upstream defaults
socketutil.DEFAULT_BLOCK_TIMEOUT = 60
socketutil.DEFAULT_TOTAL_TIMEOUT = -1

--- Update the timeout values.
-- Note that this only affects socket polling,
-- c.f., LuaSocket's timeout_getretry @ src/timeout.c & usage in src/usocket.c
-- Moreover, the timeout is actually *reset* between polls (via timeout_markstart, e.g. in buffer_meth_receive).
-- So, in practice, this timeout only helps *very* bad connections (on one end or the other),
-- and you'd be hard-pressed to ever hit the *total* timeout, since the starting point is reset extremely often.
-- In our case, we want to enforce an *actual* limit on how much time we're willing to block for, start to finish.
-- We do that via the custom sinks below, which will start ticking as soon as the first chunk of data is received.
-- To simplify, in most cases, the socket timeout matters *before* we receive data,
-- and the sink timeout *once* we've started receiving data (at which point the socket timeout is reset every chunk).
-- In practice, that means you don't want to set block_timeout too low,
-- as that's what the socket timeout will end up using most of the time.
-- Note that name resolution happens earlier and one level lower (e.g., glibc),
-- so name resolution delays will fall outside of these timeouts.
-- Returns the block & total timeouts now in effect, so callers can report them later (e.g., via describe_error()).
function socketutil:set_timeout(block_timeout, total_timeout)
    self.block_timeout = block_timeout or 5
    self.total_timeout = total_timeout or 15

    -- Also update the actual LuaSocket & LuaSec constants, because:
    -- 1. LuaSocket's `open` does a `settimeout` *after* create with this constant
    -- 2. Rogue code might be attempting to enforce them
    http.TIMEOUT = self.block_timeout
    https.TIMEOUT = self.block_timeout
    return self.block_timeout, self.total_timeout
end

--- Reset timeout values to LuaSocket defaults.
function socketutil:reset_timeout()
    self.block_timeout = self.DEFAULT_BLOCK_TIMEOUT
    self.total_timeout = self.DEFAULT_TOTAL_TIMEOUT

    http.TIMEOUT = self.block_timeout
    https.TIMEOUT = self.block_timeout
end

--- Monkey-patch LuaSocket's `socket.tcp` in order to honor tighter timeouts, to avoid blocking the UI for too long.
-- NOTE: While we could use a custom `create` function for HTTP LuaSocket `request`s,
--       with HTTPS, the way LuaSocket/LuaSec handles those is much more finicky,
--       because LuaSocket's adjustrequest function (in http.lua) passes the adjusted nreqt table to it,
--       but only when it does the automagic scheme handling, not when it's set by the caller :/.
--       And LuaSec's own `request` function overload *forbids* setting create, because of similar shenanigans...
-- TL;DR: Just monkey-patching socket.tcp directly will affect both HTTP & HTTPS
--        without us having to maintain a tweaked version of LuaSec's `https.tcp` function...
local real_socket_tcp = socket.tcp
function socketutil.tcp()
    -- Based on https://stackoverflow.com/a/6021774
    local req_sock = real_socket_tcp()
    req_sock:settimeout(socketutil.block_timeout, "b")
    req_sock:settimeout(socketutil.total_timeout, "t")
    return req_sock
end
socket.tcp = socketutil.tcp

--- Enable HTTPS through an HTTP CONNECT proxy.
-- Stock LuaSec (ssl.https) refuses to use an HTTP proxy for HTTPS and never
-- opens a CONNECT tunnel, while LuaSocket's own proxy handling only emits
-- absolute-form requests (which an HTTP CONNECT proxy rejects). As a result any
-- https:// request issued while an HTTP proxy is configured fails -- OPDS, the
-- news downloader, Wallabag, WebDAV, OTA, Wikipedia, ... all go through
-- socket.http.request. We wrap it here so that, for https targets with a proxy
-- set, we open a real CONNECT tunnel and TLS-wrap it.
-- See https://github.com/koreader/koreader/issues/14693
local real_http_request = http.request

-- TLS config mirroring LuaSec https.lua defaults. Like stock KOReader HTTPS,
-- this does not verify certificates (verify = "none"). These are only defaults:
-- connect_tunnel_create() fills them in for TLS keys the caller did not set, so
-- caller-supplied TLS params (verify, cafile, ...) still take effect.
local https_tls_cfg = {
    protocol = "any",
    options  = { "all", "no_sslv2", "no_sslv3", "no_tlsv1" },
    verify   = "none",
    mode     = "client",
}

-- Forward the SSL socket's methods onto the connection wrapper (as https.lua's reg()).
local function reg_ssl_conn(conn)
    local mt = getmetatable(conn.sock).__index
    for name, method in pairs(mt) do
        if type(method) == "function" then
            conn[name] = function(self, ...) return method(self.sock, ...) end
        end
    end
end

-- A LuaSocket `create` that opens a CONNECT tunnel through `proxy` (a parsed
-- url table) and then TLS-wraps it. connect(host, port) receives the *real*
-- target host/port because http_request() below temporarily hides http.PROXY
-- from socket.http for the duration of the call.
-- `reqt` is the request table, used as the ssl.wrap params: caller-supplied TLS
-- fields (verify, cafile, certificate, ...) are honoured, with https_tls_cfg
-- filling the rest, mirroring how stock LuaSec https.tcp treats the request as
-- its ssl params. ssl.wrap ignores the non-TLS fields.
local function connect_tunnel_create(proxy, reqt)
    local proxy_host = proxy.host
    local proxy_port = tonumber(proxy.port) or 3128

    local params = {}
    for k, v in pairs(reqt) do params[k] = v end
    for k, v in pairs(https_tls_cfg) do
        if params[k] == nil then params[k] = v end
    end
    params.mode = "client"

    return function()
        local conn = {}
        conn.sock = socket.try(socket.tcp())
        function conn:close()
            if self.sock then return self.sock:close() end
        end
        local st = getmetatable(conn.sock).__index.settimeout
        function conn:settimeout()
            return st(self.sock, http.TIMEOUT)
        end
        -- Return nil, err on failure (rather than raising) so LuaSocket's
        -- newtry finalizer in http.open closes the socket and the error
        -- surfaces as a normal nil, err request result.
        function conn:connect(host, port)
            local ok, err = self.sock:connect(proxy_host, proxy_port)
            if not ok then return nil, err end

            -- IPv6 literals must be bracketed in the request-line / Host authority.
            local authority = host:find(":", 1, true) and ("[" .. host .. "]") or host
            local msg = ("CONNECT %s:%s HTTP/1.1\r\nHost: %s:%s\r\n"):format(
                authority, port, authority, port)
            if proxy.user and proxy.password then
                msg = msg .. "Proxy-Authorization: Basic " ..
                    mime.b64(proxy.user .. ":" .. proxy.password) .. "\r\n"
            end
            msg = msg .. "\r\n"
            ok, err = self.sock:send(msg)
            if not ok then return nil, err end

            local line
            line, err = self.sock:receive("*l")
            if not line then return nil, err end
            local status = line:match("HTTP/%d%.%d%s+(%d%d%d)")
            while line and line ~= "" do -- drain the rest of the proxy response headers
                line, err = self.sock:receive("*l")
                if err then return nil, err end
            end
            if status ~= "200" then
                return nil, "proxy CONNECT failed: " .. tostring(status or "no response")
            end

            local sslsock
            sslsock, err = ssl.wrap(self.sock, params)
            if not sslsock then return nil, err end
            self.sock = sslsock
            self.sock:sni(host)
            self.sock:settimeout(http.TIMEOUT)
            ok, err = self.sock:dohandshake()
            if not ok then return nil, err end
            reg_ssl_conn(self)
            return 1
        end
        return conn
    end
end

--- Wrapper around socket.http.request that tunnels https:// through an HTTP proxy.
-- No-op (delegates to the original) for http:// targets, when no proxy is set,
-- for localhost targets, or when the caller already supplied a create.
function socketutil.http_request(reqt, body)
    local is_string = type(reqt) == "string"

    -- Determine whether this is an https request and to which host. Supports
    -- string urls, table requests with a url, and component-form tables
    -- (scheme/host/path with no url field).
    local is_https, host
    if is_string then
        is_https = reqt:find("^https://") ~= nil
        host = is_https and socketurl.parse(reqt).host or nil
    elseif not reqt.create then
        -- Explicit scheme/host override the url (as LuaSocket's adjustrequest
        -- does); `or {}` guards against socketurl.parse returning nil (empty url).
        local parsed = type(reqt.url) == "string" and socketurl.parse(reqt.url) or {}
        is_https = (reqt.scheme or parsed.scheme) == "https"
        host = reqt.host or parsed.host
    end

    local proxy_url = (not is_string and reqt.proxy) or http.PROXY
    if is_https and proxy_url and host
        and host ~= "localhost" and host ~= "127.0.0.1" and host ~= "::1" then
        local proxy = socketurl.parse(proxy_url)
        if not proxy then return real_http_request(reqt, body) end
        local result_table, nreqt
        if is_string then
            result_table = {}
            nreqt = {
                url    = reqt,
                method = body and "POST" or "GET",
                sink   = ltn12.sink.table(result_table),
            }
            if body then
                nreqt.source  = ltn12.source.string(body)
                nreqt.headers = {
                    ["content-length"] = tostring(#body),
                    ["content-type"]   = "application/x-www-form-urlencoded",
                }
            end
        else
            -- Shallow-copy so we never mutate the caller's request table
            -- (it may be reused for retries).
            nreqt = {}
            for k, v in pairs(reqt) do nreqt[k] = v end
        end
        nreqt.proxy = nil
        nreqt.create = connect_tunnel_create(proxy, nreqt)
        -- Hide the global proxy so socket.http passes the real Host to our
        -- connector and emits an origin-form request over the tunnel.
        -- Restore it unconditionally: socket.http.request re-raises non-table
        -- Lua errors (e.g. from a sink/source callback), which would
        -- otherwise leave http.PROXY nil for the rest of the session.
        local saved_proxy = http.PROXY
        http.PROXY = nil
        local ok, res, code, headers, status = pcall(real_http_request, nreqt)
        http.PROXY = saved_proxy
        if not ok then error(res, 0) end
        -- Match stock: on the string path, return the body only on success
        -- (res is 1); a transport failure returns nil, err like stock request.
        if res and is_string then
            return table.concat(result_table), code, headers, status
        end
        return res, code, headers, status
    end
    return real_http_request(reqt, body)
end
http.request = socketutil.http_request

--- Various timeout return codes
socketutil.TIMEOUT_CODE         = "timeout"      -- from LuaSocket's io.c
socketutil.SSL_HANDSHAKE_CODE   = "wantread"     -- from LuaSec's ssl.c
socketutil.SINK_TIMEOUT_CODE    = "sink timeout" -- from our own socketutil
-- NOTE: Despite its legacy name above, LuaSec returns "wantread"/"wantwrite" whenever the socket wait times out
--       while OpenSSL is waiting on the peer, i.e., during the handshake *or* while sending/receiving data.
socketutil.SSL_WANTREAD_CODE    = "wantread"     -- from LuaSec's ssl.c
socketutil.SSL_WANTWRITE_CODE   = "wantwrite"    -- from LuaSec's ssl.c

--- Translate a LuaSocket/LuaSec error code into a human-readable explanation.
-- Returns nil for codes it doesn't know about (e.g., HTTP status codes), so callers can fall back to their own text.
-- @param code The error code returned by LuaSocket/LuaSec (e.g., the first return value of http.request)
-- @param block_timeout (required) The block timeout (in seconds) that was in effect for the request.
-- @param total_timeout (required) The total timeout (in seconds) that was in effect for the request.
-- NOTE: Don't read socketutil.block_timeout/total_timeout here: callers usually call reset_timeout()
--       right after the request, so by the time we get here those hold the defaults, not what was in effect.
--       Use the values returned by set_timeout(). If they're missing anyway, the duration is just omitted.
function socketutil.describe_error(code, block_timeout, total_timeout)
    if type(code) ~= "string" then
        return nil
    end
    local _ = require("gettext")
    local msg
    if code == socketutil.TIMEOUT_CODE then
        msg = block_timeout and T(_("Connection timed out: no response within %1 seconds."), block_timeout)
                             or _("Connection timed out: no response.")
    elseif code == socketutil.SSL_WANTREAD_CODE then
        msg = block_timeout and T(_("Secure connection timed out: no data received within %1 seconds."), block_timeout)
                             or _("Secure connection timed out: no data received.")
    elseif code == socketutil.SSL_WANTWRITE_CODE then
        msg = block_timeout and T(_("Secure connection timed out: could not send data within %1 seconds."), block_timeout)
                             or _("Secure connection timed out: could not send data.")
    elseif code == socketutil.SINK_TIMEOUT_CODE then
        msg = total_timeout and T(_("Transfer aborted: took longer than %1 seconds."), total_timeout)
                             or _("Transfer aborted: took too long.")
    elseif code == "closed" then
        msg = _("Connection closed by the server.")
    end
    if msg then
        -- Keep the raw code around, it's what people will search for or paste into bug reports.
        return T("%1 (%2)", msg, code)
    end
end

-- NOTE: Use os.time() for simplicity's sake (we don't really need subsecond precision).
--       LuaSocket itself is already using gettimeofday anyway (although it does the maths, like ffi/util's getTimestamp).
--- Custom version of `ltn12.sink.table` that honors total_timeout
function socketutil.table_sink(t)
    if socketutil.total_timeout < 0 then
        return ltn12.sink.table(t)
    end

    local start_ts = os.time()
    t = t or {}
    local f = function(chunk, err)
        if chunk then
            if os.time() - start_ts > socketutil.total_timeout then
                return nil, socketutil.SINK_TIMEOUT_CODE
            end
            table.insert(t, chunk)
        end
        return 1
    end
    return f, t
end

--- Custom version of `ltn12.sink.file` that honors total_timeout
function socketutil.file_sink(handle, io_err)
    if socketutil.total_timeout < 0 then
        return ltn12.sink.file(handle, io_err)
    end

    if handle then
        local start_ts = os.time()
        return function(chunk, err)
            if not chunk then
                handle:close()
                return 1
            else
                if os.time() - start_ts > socketutil.total_timeout then
                    handle:close()
                    return nil, socketutil.SINK_TIMEOUT_CODE
                end
                return handle:write(chunk)
            end
        end
    else
        return nil, io_err or "unable to open file"
    end
end

function socketutil.redact_headers(headers)
    local sensitive_headers = {
        ["authorization"] = true,
        ["cookie"] = true,
        ["proxy-authorization"] = true,
        ["set-cookie"] = true,
    }
    local safe_headers = {}
    for key, value in pairs(headers) do
        if sensitive_headers[key] then
            safe_headers[key] = "REDACTED"
        else
            safe_headers[key] = value
        end
    end
    return safe_headers
end

function socketutil.redact_request(request)
    local sensitive_props = {
        ["password"] = true,
        ["user"] = true,
    }
    local safe_request = {}
    for key, value in pairs(request) do
        if sensitive_props[key] then
            safe_request[key] = "REDACTED"
        elseif key == "headers" then
            safe_request[key] = socketutil.redact_headers(value)
        else
            safe_request[key] = value
        end
    end
    return safe_request
end

function socketutil.chainSinkWithProgressCallback(sink, progressCallback)
    if sink == nil or progressCallback == nil then
        return sink
    end

    local closed = false
    local safe_sink = function(chunk, err)
        if closed then return nil, "cancelled" end
        return sink(chunk, err)
    end
    local downloaded_bytes = 0
    local progress_reporter_filter = function(chunk, err)
        if chunk ~= nil then
            -- accumulate the downloaded bytes so we don't need to check the actual file every time
            downloaded_bytes = downloaded_bytes + chunk:len()
            if progressCallback(downloaded_bytes) == false then
                closed = true
            end
        end
        return chunk, err
    end

    return ltn12.sink.chain(progress_reporter_filter, safe_sink)
end

function socketutil.chainSourceWithProgressCallback(source, progressCallback, uploaded_bytes)
    if source == nil or progressCallback == nil then
        return source
    end

    local closed = false
    local safe_source = function()
        if closed then return nil, "cancelled" end
        return source()
    end
    uploaded_bytes = uploaded_bytes or 0
    local progress_reporter_filter = function(chunk, err)
        if chunk ~= nil then
            -- accumulate the uploaded_bytes so we don't need to check the actual file every time
            uploaded_bytes = uploaded_bytes + chunk:len()
            if progressCallback(uploaded_bytes) == false then
                closed = true
            end
        end
        return chunk, err
    end

    return ltn12.source.chain(safe_source, progress_reporter_filter)
end

return socketutil
