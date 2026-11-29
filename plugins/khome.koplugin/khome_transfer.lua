--[[
"Send books over Wi-Fi": a small web server that only runs while its screen is open.

A phone or computer on the same Wi-Fi opens the page (QR code or typed address),
picks book files, and each one is streamed straight into the library folder.

Layers, from pure to device-bound:

  Transfer.sanitizeFilename / isBookName / uniqueName / targetDir / parseHead …
      plain functions, no sockets, no UI.
  Transfer.Session    what one open screen shares: folder, token, limits, events.
      session:newConnection() gives an HTTP/1.1 state machine that is fed bytes in
      whatever pieces they arrive (conn:feed(data), conn:takeOutput()).
  Transfer.Server     non-blocking LuaSocket listener; server:poll(budget) moves
      bytes between sockets and connections and never waits.
  Transfer.Service    glue for the device: picks folder, address and token, opens the
      Kindle firewall for the port, keeps the device awake, polls from UIManager,
      and tells the library when a book has arrived.

Security rules (see KHOME_PROMPT.md §3):
  * The only requests that work without the session token are GET / (the static
    page) — everything else answers 403. The token is 80 random bits from
    /dev/urandom, lives in the QR code (as the URL fragment, so browsers never send
    it in a request line or Referer) and is shown on screen as a code to type.
    It is never logged.
  * File names are reduced to a bare name, must end in a known book type, and are
    only ever created inside the target folder. Nothing is overwritten.
  * Uploads go to "<name>.khome.part" and are renamed when complete; partial files
    are removed on any error, disconnect, timeout or stop.
  * There is no listing, no download, and no shell command built from request data.
--]]

local bit = require("bit")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local socket = require("socket")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local Page = require("khome_transfer_page")

local Transfer = {
    DEFAULT_PORT = 8080,
    PORT_TRIES = 20,                     -- 8080 … 8099
    MAX_SIZE = 500 * 1024 * 1024,        -- biggest book accepted
    FREE_RESERVE = 16 * 1024 * 1024,     -- space always left free on the drive
    MAX_HEAD = 16 * 1024,                -- biggest request head (request line + headers)
    MAX_NAME_BYTES = 200,                -- leaves room for " (99)" and the .part suffix in 255
    MAX_DISCARD = 32 * 1024 * 1024,      -- how much of a refused upload we swallow so the browser reads our answer
    MAX_CONNECTIONS = 8,
    CHUNK = 64 * 1024,                   -- bytes read from a socket at a time
    POLL_BUDGET_S = 0.02,                -- longest one poll may keep the UI loop
    IDLE_CLOSE_S = 10 * 60,              -- the screen closes itself after this long with no visitor
    PART_SUFFIX = ".khome.part",
    TOKEN_HEADER = "x-khome-token",
}

-- Book types we accept, most common first (this order is also the file picker's).
-- A type is only offered if this build of the reader can open it.
Transfer.BOOK_EXTENSIONS = {
    "epub", "pdf", "mobi", "azw", "azw3", "fb2", "fb2.zip", "cbz", "cbr", "djvu",
    "txt", "html", "htm", "docx", "doc", "rtf", "odt", "md", "chm", "prc", "pdb",
    "fb3", "epub3", "xhtml", "djv", "cbt", "xps", "txt.zip", "html.zip", "htm.zip", "rtf.zip",
}

-- --------------------------------------------------------------------------
-- Small helpers

local function isDir(path)
    return lfs.attributes(path, "mode") == "directory"
end

local function exists(path)
    return lfs.attributes(path, "mode") ~= nil
end

function Transfer.randomBytes(n)
    local f = io.open("/dev/urandom", "rb")
    if not f then return nil end
    local bytes = f:read(n)
    f:close()
    if not bytes or #bytes ~= n then return nil end
    return bytes
end

local function randomHex(n)
    local bytes = Transfer.randomBytes(n)
    if not bytes then return nil end
    return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

-- Compare without stopping at the first difference.
local function sameString(a, b)
    if #a ~= #b then return false end
    local diff = 0
    for i = 1, #a do
        diff = bit.bor(diff, bit.bxor(a:byte(i), b:byte(i)))
    end
    return diff == 0
end

-- --------------------------------------------------------------------------
-- Token (the code on the screen)

-- Crockford's base32: no I, L, O or U, so a typed code can't be misread.
local CODE_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

--- A new session token: 16 characters carrying 80 random bits, or nil if the
--- system has no random source (we never fall back to a guessable one).
function Transfer.newToken()
    local bytes = Transfer.randomBytes(10)
    if not bytes then return nil end
    local out, acc, nbits = {}, 0, 0
    for i = 1, #bytes do
        acc = acc * 256 + bytes:byte(i)
        nbits = nbits + 8
        while nbits >= 5 do
            nbits = nbits - 5
            local index = math.floor(acc / 2 ^ nbits)
            acc = acc - index * 2 ^ nbits
            out[#out + 1] = CODE_ALPHABET:sub(index + 1, index + 1)
        end
    end
    return table.concat(out)
end

--- What a person typed (any case, with or without dashes, O for 0, I or L for 1)
--- brought to the token's own form.
function Transfer.normalizeToken(text)
    if type(text) ~= "string" or #text > 64 then return "" end
    local token = text:upper():gsub("[^%w]", "")
    token = token:gsub("O", "0"):gsub("[IL]", "1")
    return token
end

--- "ABCDEFGHJKMNPQRS" -> "ABCD-EFGH-JKMN-PQRS"
function Transfer.formatCode(token)
    local groups = {}
    for group in token:gmatch("..?.?.?") do groups[#groups + 1] = group end
    return table.concat(groups, "-")
end

--- True if `given` (as received) is the session token.
function Transfer.checkToken(expected, given)
    if type(expected) ~= "string" or #expected < 13 then return false end
    local token = Transfer.normalizeToken(given)
    if token == "" then return false end
    return sameString(expected, token)
end

-- --------------------------------------------------------------------------
-- File names

local registry_checked, registry = false, nil
local function documentRegistry()
    if not registry_checked then
        registry_checked = true
        local ok, res = pcall(require, "document/documentregistry")
        if ok and type(res) == "table" and res.hasProvider then registry = res end
    end
    return registry
end

-- The book type a name ends with ("fb2.zip" before "zip"), or nil.
local function bookExtension(name)
    local lower = name:lower()
    local best
    for _i, ext in ipairs(Transfer.BOOK_EXTENSIONS) do
        local tail = "." .. ext
        if #lower > #tail and lower:sub(-#tail) == tail and (not best or #ext > #best) then
            best = ext
        end
    end
    return best
end

--- True if the name ends in a book type from our list that the reader can open.
function Transfer.isBookName(name)
    if type(name) ~= "string" or not bookExtension(name) then return false end
    local reg = documentRegistry()
    if reg then
        return reg:hasProvider(name) and true or false
    end
    return true
end

--- The book types offered to the browser's file picker.
function Transfer.acceptedExtensions()
    local list = {}
    for _i, ext in ipairs(Transfer.BOOK_EXTENSIONS) do
        if Transfer.isBookName("x." .. ext) then list[#list + 1] = ext end
    end
    return list
end

-- Invisible characters that can make a name display as something it isn't
-- (direction overrides and marks, zero-width characters, line separators, BOM).
local function stripInvisible(name)
    name = name:gsub("\226\128[\139-\143\168-\174]", "")  -- U+200B-200F, U+2028-202E
    name = name:gsub("\226\129[\166-\169]", "")           -- U+2066-2069
    name = name:gsub("\239\187\191", "")                  -- U+FEFF
    return name
end

--[[--
Turn a name sent by a browser into a safe file name for the library folder.

Returns the name, or nil and a short reason: "empty", "control", "dots", "hidden",
"type".
--]]
function Transfer.sanitizeFilename(raw)
    if type(raw) ~= "string" or raw == "" then return nil, "empty" end
    -- Control characters (NUL, newlines, escapes, DEL and the C1 block) never belong in a book's name.
    if raw:find("[%z\1-\31\127]") or raw:find("\194[\128-\159]") then return nil, "control" end
    local name = util.fixUtf8(raw, "_")
    -- No folders: refuse anything that tries to climb, keep only the last part of the rest.
    for part in name:gmatch("[^/\\]+") do
        if part == ".." then return nil, "dots" end
    end
    name = name:gsub("^.*[/\\]", "")
    name = stripInvisible(name)
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return nil, "empty" end
    if name:sub(1, 1) == "." then return nil, "hidden" end
    -- Characters the Kindle's drive (FAT) can't store.
    name = name:gsub('[:*?"<>|]', "_")
    if not Transfer.isBookName(name) then return nil, "type" end

    local ext = name:sub(-(#bookExtension(name) + 1)) -- as written, e.g. ".EPUB"
    local stem = name:sub(1, #name - #ext)
    local room = Transfer.MAX_NAME_BYTES - #ext
    if #stem > room then
        -- Cut on a character boundary.
        local cut = room
        while cut > 0 and stem:byte(cut + 1) >= 128 and stem:byte(cut + 1) < 192 do
            cut = cut - 1
        end
        stem = stem:sub(1, cut)
    end
    stem = stem:gsub("[%.%s]+$", "")
    if stem == "" then return nil, "empty" end
    return stem .. ext
end

--[[--
A name for a new book in `dir` that doesn't collide with anything already there or
on its way: "Title.epub", then "Title (2).epub", "Title (3).epub", …
--]]
function Transfer.uniqueName(dir, name, exists_func)
    exists_func = exists_func or exists
    local ext = bookExtension(name)
    local stem, tail
    if ext then
        tail = name:sub(-(#ext + 1))
        stem = name:sub(1, #name - #tail)
    else
        stem, tail = name:match("^(.*)(%.[^.]*)$")
        if not stem then stem, tail = name, "" end
    end
    for i = 1, 999 do
        local candidate = i == 1 and name or string.format("%s (%d)%s", stem, i, tail)
        local path = dir .. "/" .. candidate
        if not exists_func(path) and not exists_func(path .. Transfer.PART_SUFFIX) then
            return candidate
        end
    end
    return nil
end

--[[--
The folder received books go to: the library's home folder, or its "documents"
folder on a Kindle (where the Kindle itself keeps books).

Everything can be overridden for tests: opts.home_dir (the setting), opts.device_home,
opts.is_kindle, opts.is_dir(path).
--]]
function Transfer.targetDir(opts)
    opts = opts or {}
    local is_dir = opts.is_dir or isDir
    local Device
    if opts.device_home == nil or opts.is_kindle == nil then Device = require("device") end
    local setting = opts.home_dir
    if setting == nil and G_reader_settings then setting = G_reader_settings:readSetting("home_dir") end
    local device_home = opts.device_home
    if device_home == nil then device_home = Device.home_dir end
    local is_kindle = opts.is_kindle
    if is_kindle == nil then is_kindle = Device:isKindle() end

    for _i, home in ipairs({ setting or false, device_home or false }) do
        if type(home) == "string" and home ~= "" then
            if #home > 1 then home = home:gsub("/+$", "") end
            if is_dir(home) then
                if is_kindle and not home:find("/documents$") and is_dir(home .. "/documents") then
                    return home .. "/documents"
                end
                return home
            end
        end
    end
    return nil
end

--- Remove what an interrupted transfer (crash, power loss) left behind.
function Transfer.removeStaleParts(dir)
    if not isDir(dir) then return 0 end
    local suffix = Transfer.PART_SUFFIX
    local stale = {}
    for entry in lfs.dir(dir) do
        if #entry > #suffix and entry:sub(-#suffix) == suffix then stale[#stale + 1] = entry end
    end
    for _i, entry in ipairs(stale) do os.remove(dir .. "/" .. entry) end
    return #stale
end

-- --------------------------------------------------------------------------
-- HTTP parsing

function Transfer.urlDecode(text)
    return (text:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

function Transfer.parseQuery(query)
    local values = {}
    for pair in (query or ""):gmatch("[^&]+") do
        local key, value = pair:match("^([^=]*)=?(.*)$")
        key = Transfer.urlDecode(key)
        if values[key] == nil then values[key] = Transfer.urlDecode(value) end
    end
    return values
end

--[[--
Parse a request head (request line and headers, with or without the final blank line).

Returns { method, target, path, query = {…}, version = "1.1", headers = { lowercase = value },
content_length = number or nil }, or nil and the HTTP status to answer with.
--]]
function Transfer.parseHead(head)
    if type(head) ~= "string" then return nil, 400 end
    head = head:gsub("\r\n\r\n$", ""):gsub("\r\n$", "")
    local lines = {}
    for line in (head .. "\r\n"):gmatch("(.-)\r\n") do lines[#lines + 1] = line end
    local request_line = lines[1]
    if not request_line then return nil, 400 end
    local method, target, minor = request_line:match("^(%u+) (%S+) HTTP/1%.([01])$")
    if not method then return nil, 400 end
    if target:sub(1, 1) ~= "/" or target:find("[%z\1-\32\127]") then return nil, 400 end

    local headers = {}
    for i = 2, #lines do
        local line = lines[i]
        local name, value = line:match("^([%w!#$%%&'*+%-.^_`|~]+):[ \t]*(.-)[ \t]*$")
        if not name or value:find("[%z\1-\8\10-\31\127]") then return nil, 400 end
        name = name:lower()
        if headers[name] == nil then
            headers[name] = value
        elseif name == "content-length" then
            if headers[name] ~= value then return nil, 400 end
        else
            headers[name] = headers[name] .. ", " .. value
        end
    end

    local content_length
    if headers["content-length"] ~= nil then
        local digits = headers["content-length"]
        if not digits:find("^%d+$") or #digits > 15 then return nil, 400 end
        if headers["transfer-encoding"] ~= nil then return nil, 400 end
        content_length = tonumber(digits)
    end

    local path, query = target:match("^([^?]*)%??(.*)$")
    return {
        method = method,
        target = target,
        path = path,
        query = Transfer.parseQuery(query),
        version = "1." .. minor,
        headers = headers,
        content_length = content_length,
    }
end

local REASONS = {
    [100] = "Continue", [200] = "OK", [201] = "Created", [400] = "Bad Request", [403] = "Forbidden",
    [404] = "Not Found", [405] = "Method Not Allowed", [408] = "Request Timeout",
    [411] = "Length Required", [413] = "Content Too Large", [431] = "Request Header Fields Too Large",
    [500] = "Internal Server Error", [503] = "Service Unavailable", [507] = "Insufficient Storage",
}

-- --------------------------------------------------------------------------
-- Session: what all connections of one open screen share

local Session = {}
Session.__index = Session
Transfer.Session = Session

--[[--
  dir        folder books are saved to (required)
  token      the session token (required)
  max_size   biggest upload in bytes (default Transfer.MAX_SIZE)
  on_event   function(kind, info): "start", "progress", "done", "failed"
  free_space function(dir) -> bytes available (default: util.diskUsage)
--]]
function Session:new(o)
    o = setmetatable(o or {}, self)
    assert(type(o.dir) == "string" and o.dir ~= "", "Session needs a folder")
    assert(type(o.token) == "string" and #o.token >= 13, "Session needs a token")
    o.max_size = o.max_size or Transfer.MAX_SIZE
    o.reserve = o.reserve or Transfer.FREE_RESERVE
    o.nonce = o.nonce or randomHex(16)
    assert(o.nonce, "no random source")
    o.pending_bytes = 0 -- bytes still expected by uploads in progress
    o.received = 0      -- books saved so far
    return o
end

function Session:checkToken(given)
    return Transfer.checkToken(self.token, given)
end

function Session:freeSpace()
    if self.free_space then return self.free_space(self.dir) end
    return util.diskUsage(self.dir).available
end

function Session:page()
    if not self._page then
        self._page = Page.render{ nonce = self.nonce, ext = Transfer.acceptedExtensions() }
    end
    return self._page
end

function Session:emit(kind, info)
    if not self.on_event then return end
    local ok, err = pcall(self.on_event, kind, info)
    if not ok then logger.warn("khome transfer: event handler failed:", err) end
end

-- --------------------------------------------------------------------------
-- Connection: an HTTP/1.1 state machine fed with bytes
--
--   state "head"     collecting a request head
--         "body"     streaming an accepted upload to its .part file
--         "discard"  swallowing the body of a refused request, then closing
--         "closed"   nothing more will be read; close once the output is sent

local Conn = {}
Conn.__index = Conn

function Session:newConnection()
    return setmetatable({ session = self, state = "head", buf = "", out = {}, unread = 0 }, Conn)
end

--- Bytes waiting to be sent to the client ("" if none).
function Conn:takeOutput()
    if #self.out == 0 then return "" end
    local data = table.concat(self.out)
    self.out = {}
    return data
end

-- Queue a response. If `close` is set the connection ends after it; a request body
-- the client is still sending is swallowed first (up to a limit) so that the
-- browser gets to read the answer instead of a connection reset.
function Conn:respond(status, content_type, body, close, extra_headers)
    local lines = {
        string.format("HTTP/1.1 %d %s", status, REASONS[status] or "Error"),
        "Content-Type: " .. content_type,
        "Content-Length: " .. #body,
        "X-Content-Type-Options: nosniff",
        "X-Frame-Options: DENY",
        "Referrer-Policy: no-referrer",
        "Cache-Control: no-store",
        "Connection: " .. (close and "close" or "keep-alive"),
    }
    -- Tell browsers to drop an idle connection before we do (see STALL_S.head).
    if not close then lines[#lines + 1] = "Keep-Alive: timeout=15" end
    local has_csp = false
    for _i, line in ipairs(extra_headers or {}) do
        lines[#lines + 1] = line
        if line:find("^Content%-Security%-Policy:") then has_csp = true end
    end
    if not has_csp then
        lines[#lines + 1] = "Content-Security-Policy: default-src 'none'; frame-ancestors 'none'"
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = self.head_only and "" or body
    self.out[#self.out + 1] = table.concat(lines, "\r\n")
    self.buf = ""
    if not close then
        self.state = "head"
    elseif self.unread > 0 then
        self.state = "discard"
        self.discard_left = math.min(self.unread, Transfer.MAX_DISCARD)
    else
        self.state = "closed"
    end
end

function Conn:json(status, value, close, extra_headers)
    self:respond(status, "application/json; charset=utf-8", Page.json(value), close, extra_headers)
end

-- An error always ends the connection.
function Conn:fail(status, code, message, extra_headers)
    self:json(status, { ok = false, error = code, message = message }, true, extra_headers)
end

local MESSAGES = {
    bad_request = _("The Kindle didn't understand that request."),
    not_found = _("There is nothing at this address."),
    method = _("That isn't possible here."),
    forbidden = _("This page is out of date. Scan the code on the Kindle screen again, or type the code it shows now."),
    name = _("This file's name can't be used on the Kindle. Rename it and try again."),
    type = _("This isn't a book file the Kindle can open."),
    length = _("The browser didn't say how big the file is. Try another browser."),
    empty = _("This file is empty."),
    space = _("The Kindle doesn't have enough free space for this book."),
    save = _("The Kindle couldn't save this book. Try again."),
}

local function requestToken(req)
    return req.headers[Transfer.TOKEN_HEADER] or req.query.t
end

-- A browser on another site may not talk to us: if the request says where it comes
-- from, that has to be this very address.
local function sameOrigin(req)
    local origin = req.headers["origin"]
    if origin == nil then return true end
    local host = req.headers["host"]
    return host ~= nil and origin:lower() == "http://" .. host:lower()
end

local ROUTES = {}

ROUTES["/"] = {
    methods = { GET = true, HEAD = true }, allow = "GET, HEAD",
    handle = function(conn, req, keep)
        local nonce = conn.session.nonce
        conn:respond(200, "text/html; charset=utf-8", conn.session:page(), not keep, {
            "Content-Security-Policy: " .. Page.csp(nonce),
        })
    end,
}
ROUTES["/index.html"] = ROUTES["/"]

ROUTES["/api/hello"] = {
    methods = { GET = true }, allow = "GET", token = true,
    handle = function(conn, req, keep)
        local session = conn.session
        conn:json(200, {
            ok = true,
            max = session.max_size,
            free = math.max(0, (session:freeSpace() or 0) - session.reserve - session.pending_bytes),
            ext = Transfer.acceptedExtensions(),
        }, not keep)
    end,
}

ROUTES["/upload"] = {
    methods = { PUT = true, POST = true }, allow = "PUT, POST", token = true,
    handle = function(conn, req, keep)
        conn:beginUpload(req, keep)
    end,
}

function Conn:onHead(head)
    self.head_only = false
    local req, status = Transfer.parseHead(head)
    if not req then
        return self:fail(status or 400, "bad_request", MESSAGES.bad_request)
    end
    local keep = req.version == "1.1" and not (req.headers["connection"] or ""):lower():find("close", 1, true)
    local has_body = (req.content_length or 0) > 0 or req.headers["transfer-encoding"] ~= nil
    local expects_continue = (req.headers["expect"] or ""):lower() == "100-continue"
    -- What the client will still send if we refuse (nothing if it is waiting for "100 Continue").
    self.unread = expects_continue and 0 or (req.content_length or 0)
    self.head_only = req.method == "HEAD"

    local route = ROUTES[req.path]
    if not route then
        return self:fail(404, "not_found", MESSAGES.not_found)
    end
    if not route.methods[req.method] then
        return self:fail(405, "method", MESSAGES.method, { "Allow: " .. route.allow })
    end
    if not sameOrigin(req) or (route.token and not self.session:checkToken(requestToken(req))) then
        return self:fail(403, "forbidden", MESSAGES.forbidden)
    end
    -- Only uploads carry a body; anything else that tries is answered and dropped.
    if has_body and req.path ~= "/upload" then keep = false end
    return route.handle(self, req, keep)
end

function Conn:beginUpload(req, keep)
    local session = self.session
    local raw_name = req.query.name
    if raw_name == nil and req.headers["x-khome-name"] then
        raw_name = Transfer.urlDecode(req.headers["x-khome-name"])
    end
    local name, why = Transfer.sanitizeFilename(raw_name)
    if not name then
        if why == "type" then return self:fail(400, "type", MESSAGES.type) end
        return self:fail(400, "name", MESSAGES.name)
    end
    local size = req.content_length
    if req.headers["transfer-encoding"] ~= nil or size == nil then
        self.unread = 0 -- unknown length: nothing sensible to swallow
        return self:fail(411, "length", MESSAGES.length)
    end
    if size == 0 then return self:fail(400, "empty", MESSAGES.empty) end
    if size > session.max_size then
        return self:fail(413, "too_big", T(_("This book is too big to send over Wi-Fi (the limit is %1)."),
            util.getFriendlySize(session.max_size)))
    end
    local free = session:freeSpace()
    if free and size + session.pending_bytes + session.reserve > free then
        return self:fail(507, "space", MESSAGES.space)
    end
    if not isDir(session.dir) then return self:fail(500, "save", MESSAGES.save) end
    local final = Transfer.uniqueName(session.dir, name)
    if not final then return self:fail(500, "save", MESSAGES.save) end
    local part = session.dir .. "/" .. final .. Transfer.PART_SUFFIX
    local file = io.open(part, "wb")
    if not file then return self:fail(500, "save", MESSAGES.save) end

    self.upload = { name = final, part = part, file = file, size = size, received = 0, keep = keep }
    session.pending_bytes = session.pending_bytes + size
    self.state = "body"
    self.unread = size
    if (req.headers["expect"] or ""):lower() == "100-continue" then
        self.out[#self.out + 1] = "HTTP/1.1 100 Continue\r\n\r\n"
    end
    session:emit("start", { name = final, size = size })
end

-- Close and delete the partial file of an upload that won't complete.
function Conn:dropUpload(reason)
    local up = self.upload
    if not up then return end
    self.upload = nil
    if up.file then up.file:close() end
    os.remove(up.part)
    self.session.pending_bytes = math.max(0, self.session.pending_bytes - (up.size - up.received))
    self.session:emit("failed", { name = up.name, reason = reason })
end

function Conn:writeBody(chunk)
    local up = self.upload
    local ok = up.file:write(chunk)
    up.received = up.received + #chunk
    self.unread = self.unread - #chunk
    self.session.pending_bytes = math.max(0, self.session.pending_bytes - #chunk)
    if not ok then
        self:dropUpload("write")
        local free = self.session:freeSpace()
        if free and free < self.session.reserve then
            return self:fail(507, "space", MESSAGES.space)
        end
        return self:fail(500, "save", MESSAGES.save)
    end
    if up.received < up.size then
        self.session:emit("progress", { name = up.name, size = up.size, received = up.received })
        return
    end
    self:finishUpload()
end

function Conn:finishUpload()
    local up = self.upload
    local session = self.session
    self.upload = nil
    self.unread = 0
    local ffiUtil = require("ffi/util")
    pcall(ffiUtil.fsyncOpenedFile, up.file)
    local closed = up.file:close()
    local saved = closed and lfs.attributes(up.part, "size") == up.size
    local name = up.name
    if saved and exists(session.dir .. "/" .. name) then
        -- Something else created a file with our name meanwhile: never overwrite it.
        name = Transfer.uniqueName(session.dir, name)
        saved = name ~= nil
    end
    local path = saved and (session.dir .. "/" .. name)
    if saved then saved = os.rename(up.part, path) and true or false end
    if not saved then
        os.remove(up.part)
        session:emit("failed", { name = up.name, reason = "save" })
        return self:fail(500, "save", MESSAGES.save)
    end
    pcall(ffiUtil.fsyncDirectory, path)
    session.received = session.received + 1
    self:json(201, { ok = true, name = name }, not up.keep)
    session:emit("done", { name = name, path = path, size = up.size })
end

--- Give the connection the next bytes from the client, split wherever they happen to be.
function Conn:feed(data)
    while #data > 0 do
        if self.state == "head" then
            local from = math.max(1, #self.buf - 3)
            self.buf = self.buf .. data
            data = ""
            if self.buf:find("^[\r\n]") then self.buf = self.buf:gsub("^[\r\n]+", "") end
            local _s, e = self.buf:find("\r\n\r\n", from, true)
            if e and e <= Transfer.MAX_HEAD then
                local head = self.buf:sub(1, e)
                data = self.buf:sub(e + 1)
                self.buf = ""
                self:onHead(head)
            elseif e or #self.buf > Transfer.MAX_HEAD then
                self.unread = 0
                self:fail(431, "bad_request", MESSAGES.bad_request)
            end
        elseif self.state == "body" then
            local want = self.upload.size - self.upload.received
            local chunk = data
            if #chunk > want then
                chunk = data:sub(1, want)
                data = data:sub(want + 1)
            else
                data = ""
            end
            self:writeBody(chunk)
        elseif self.state == "discard" then
            self.discard_left = self.discard_left - #data
            data = ""
            if self.discard_left <= 0 then self.state = "closed" end
        else
            return
        end
    end
end

--- The client went away, took too long, or the server is stopping.
function Conn:abort(reason)
    self:dropUpload(reason or "disconnected")
    self.state = "closed"
end

-- --------------------------------------------------------------------------
-- Server: non-blocking sockets, pumped by poll()

local Server = {}
Server.__index = Server
Transfer.Server = Server

-- Seconds a connection may sit without any bytes moving, by state.
local STALL_S = { head = 30, body = 45, discard = 10, closed = 10 }

--[[--
  session     a Transfer.Session (required)
  host        address to listen on ("*" = every interface; tests use "127.0.0.1")
  port        first port to try (0 = any free port)
  port_tries  how many consecutive ports to try
--]]
function Server:new(o)
    o = setmetatable(o or {}, self)
    assert(o.session, "Server needs a session")
    o.host = o.host or "*"
    o.port = o.port or Transfer.DEFAULT_PORT
    o.port_tries = o.port_tries or Transfer.PORT_TRIES
    o.conns = {}
    return o
end

function Server:start()
    local first = self.port
    local last_err
    for port = first, first + (first == 0 and 0 or self.port_tries - 1) do
        local listener, err = socket.bind(self.host, port, 16)
        if listener then
            listener:settimeout(0)
            local _addr, bound_port = listener:getsockname()
            self.listener = listener
            self.port = tonumber(bound_port) or port
            self.last_activity = socket.gettime()
            return true
        end
        last_err = err
    end
    return nil, last_err or "bind failed"
end

function Server:isRunning()
    return self.listener ~= nil
end

function Server:connectionCount()
    return #self.conns
end

function Server:_close(c, reason)
    if c.dead then return end
    c.dead = true
    c.http:abort(reason)
    c.sock:close()
end

-- Move what can be moved on one connection, without waiting. Returns true if any bytes moved.
function Server:_pump(c, now)
    local moved = false
    local http = c.http
    -- Read only when the client has taken what we already had to say.
    if not c.eof and #c.out == 0 and http.state ~= "closed" then
        local data, err, partial = c.sock:receive(Transfer.CHUNK)
        data = data or partial
        if data and #data > 0 then
            http:feed(data)
            moved = true
        end
        if err and err ~= "timeout" then c.eof = true end
    end
    local pending = http:takeOutput()
    if #pending > 0 then c.out = c.out .. pending end
    if #c.out > 0 then
        local sent, err, last = c.sock:send(c.out)
        local n = sent or last or 0
        if n > 0 then
            c.out = c.out:sub(n + 1)
            moved = true
        end
        if err and err ~= "timeout" then
            self:_close(c, "disconnected")
            return moved
        end
    end
    if c.eof then
        -- The client is gone (or done sending): an unfinished upload is dropped.
        http:abort("disconnected")
    end
    if #c.out == 0 then
        if http.state == "closed" then
            self:_close(c)
        elseif http.state == "discard" and not c.half_closed then
            c.half_closed = true
            c.sock:shutdown("send")
        end
    end
    if moved then c.last = now end
    return moved
end

--[[--
Do a slice of work: accept new clients, read, write, time out. Never blocks; returns
within about `budget` seconds. Returns true if any bytes moved during this call.
--]]
function Server:poll(budget)
    if not self.listener then return false end
    local now = socket.gettime()
    local deadline = now + (budget or Transfer.POLL_BUDGET_S)
    while true do
        local client = self.listener:accept()
        if not client then break end
        if #self.conns >= Transfer.MAX_CONNECTIONS then
            client:close()
        else
            client:settimeout(0)
            client:setoption("tcp-nodelay", true)
            table.insert(self.conns, { sock = client, http = self.session:newConnection(), out = "", last = now })
            self.last_activity = now
        end
    end

    local any = false
    local moved
    repeat
        moved = false
        for i = #self.conns, 1, -1 do
            local c = self.conns[i]
            if self:_pump(c, now) then moved = true end
            if c.dead then table.remove(self.conns, i) end
        end
        if moved then any = true end
        now = socket.gettime()
    until not moved or now >= deadline

    for i = #self.conns, 1, -1 do
        local c = self.conns[i]
        if now - c.last > (STALL_S[c.http.state] or 10) then
            self:_close(c, "timeout")
            table.remove(self.conns, i)
        end
    end
    if any then self.last_activity = now end
    return any
end

function Server:stop()
    for _i, c in ipairs(self.conns) do self:_close(c, "stopped") end
    self.conns = {}
    if self.listener then
        self.listener:close()
        self.listener = nil
    end
end

-- --------------------------------------------------------------------------
-- Network facts (replaceable for tests and the emulator: Transfer.net.xxx = …)

Transfer.net = {}

local function usableIPv4(ip)
    if type(ip) ~= "string" then return nil end
    local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
    if not a or a > 255 or b > 255 or c > 255 or d > 255 then return nil end
    if a == 0 or a == 127 then return nil end
    return string.format("%d.%d.%d.%d", a, b, c, d)
end
Transfer.usableIPv4 = usableIPv4

--- Pick the first usable address out of `ip -4 addr` / `ifconfig` output.
function Transfer.parseInterfaceAddress(text)
    for ip in (text or ""):gmatch("inet%s+a?d?d?r?:?%s*(%d+%.%d+%.%d+%.%d+)") do
        local good = usableIPv4(ip)
        if good then return good end
    end
    return nil
end

-- Ask the system which address it would use to reach the network. Connecting a UDP
-- socket sends nothing; it only makes the kernel choose a route.
local function routedAddress()
    local udp = socket.udp()
    if not udp then return nil end
    udp:settimeout(0)
    local ip
    if udp:setpeername("192.0.2.1", 9) then ip = udp:getsockname() end
    udp:close()
    return usableIPv4(ip)
end

-- Fixed commands only: the interface name comes from KOReader and is checked anyway.
local function interfaceAddress(interface)
    local commands
    if interface and interface:find("^[%w]+$") then
        commands = { "ip -4 addr show " .. interface, "ifconfig " .. interface }
    else
        commands = { "ip -4 addr", "ifconfig" }
    end
    for _i, command in ipairs(commands) do
        local handle = io.popen(command .. " 2>/dev/null")
        if handle then
            local text = handle:read("*a")
            handle:close()
            local ip = Transfer.parseInterfaceAddress(text)
            if ip then return ip end
        end
    end
    return nil
end

--- This device's Wi-Fi address, or nil.
function Transfer.net.localIP()
    local Device = require("device")
    if Device:isKindle() then
        -- A Kindle can have other routes (cellular, USB network): we want Wi-Fi.
        local NetworkMgr = require("ui/network/manager")
        local interface = NetworkMgr:getNetworkInterfaceName() or "wlan0"
        return interfaceAddress(interface) or routedAddress()
    end
    return routedAddress() or interfaceAddress(nil)
end

function Transfer.net.isOnline()
    local NetworkMgr = require("ui/network/manager")
    return (NetworkMgr:isWifiOn() and NetworkMgr:isConnected()) and true or false
end

--- Turn Wi-Fi on and call back once it is connected.
function Transfer.net.turnOn(callback)
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr:turnOnWifiAndWaitForConnection(callback)
end

-- --------------------------------------------------------------------------
-- Service: the server as the screen uses it

local Service = {}
Service.__index = Service
Transfer.Service = Service

-- The Kindle's firewall drops incoming connections; let ours in for as long as the
-- screen is open (platform/kindle/koreader.sh does the same for calibre). The port
-- is a number we chose ourselves; nothing from the network reaches this command.
local function firewall(open, port)
    local Device = require("device")
    if not Device:isKindle() then return end
    port = tonumber(port)
    if not port or port ~= math.floor(port) or port < 1024 or port > 65535 then return end
    local rule = string.format("INPUT -i wlan0 -p tcp --dport %d -j ACCEPT", port)
    -- Delete first in both cases, so a rule left by a crash is never doubled.
    os.execute("iptables -D " .. rule .. " >/dev/null 2>&1")
    if open then
        os.execute("iptables -A " .. rule .. " >/dev/null 2>&1")
    end
end

local function keepAwake(on)
    local Device = require("device")
    local UIManager = require("ui/uimanager")
    if on then UIManager:preventStandby() else UIManager:allowStandby() end
    -- On a Kindle the system puts the device to sleep; ask it not to (unless the
    -- Keep alive plugin already owns that switch).
    if Device:isKindle() and not require("pluginshare").keepalive then
        os.execute("lipc-set-prop com.lab126.powerd preventScreenSaver " .. (on and "1" or "0") .. " >/dev/null 2>&1")
    end
end

--[[--
  on_event  function(kind, info): the session's "start" / "progress" / "done" / "failed",
            plus "idle" when nobody has visited for Transfer.IDLE_CLOSE_S seconds
  dir, ip, host, port, max_size     overrides (tests, emulator)
--]]
function Service:new(o)
    return setmetatable(o or {}, self)
end

--- Start serving. Returns true, or nil and one of "folder", "token", "network", "port".
function Service:start()
    if self.running then return true end
    local UIManager = require("ui/uimanager")
    self.dir = self.dir or Transfer.targetDir()
    if not self.dir or not isDir(self.dir) then return nil, "folder" end
    local token = Transfer.newToken()
    if not token then return nil, "token" end
    self.ip = usableIPv4(self.ip) or Transfer.net.localIP()
    if not self.ip then return nil, "network" end

    Transfer.removeStaleParts(self.dir)
    self.session = Session:new{
        dir = self.dir,
        token = token,
        max_size = self.max_size,
        on_event = function(kind, info) self:onSessionEvent(kind, info) end,
    }
    self.server = Server:new{ session = self.session, host = self.host or "*", port = self.port or Transfer.DEFAULT_PORT }
    local ok, err = self.server:start()
    if not ok then
        logger.warn("khome transfer: no free port:", err)
        self.server, self.session = nil, nil
        return nil, "port"
    end
    self.port = self.server.port
    self.address = string.format("http://%s:%d", self.ip, self.port)
    self.url = self.address .. "/#" .. token
    self.code = Transfer.formatCode(token)

    firewall(true, self.port)
    keepAwake(true)
    self.running = true
    self._poll = function() self:poll() end
    UIManager:scheduleIn(0.1, self._poll)
    logger.info("khome transfer: listening on port", self.port)
    return true
end

function Service:onSessionEvent(kind, info)
    if kind == "done" then
        local Event = require("ui/event")
        local UIManager = require("ui/uimanager")
        UIManager:broadcastEvent(Event:new("KhomeLibraryChanged", info.path))
    end
    if self.on_event then self.on_event(kind, info) end
end

function Service:poll()
    if not self.running then return end
    local UIManager = require("ui/uimanager")
    local moved = self.server:poll(Transfer.POLL_BUDGET_S)
    if not self.running then return end -- an event handler closed the screen
    local delay
    if moved then
        delay = 0.005 -- a transfer is running: come back at once
    elseif self.server:connectionCount() > 0 then
        delay = 0.03
    else
        delay = 0.15
        if socket.gettime() - self.server.last_activity > Transfer.IDLE_CLOSE_S then
            if self.on_event then self.on_event("idle", {}) end
            if not self.running then return end
            self.server.last_activity = socket.gettime()
        end
    end
    UIManager:scheduleIn(delay, self._poll)
end

function Service:stop()
    if not self.running then return end
    self.running = false
    local UIManager = require("ui/uimanager")
    UIManager:unschedule(self._poll)
    self.server:stop()
    firewall(false, self.port)
    keepAwake(false)
    self.url, self.code = nil, nil
    logger.info("khome transfer: stopped")
end

return Transfer
