--[[
    This module implements the 'smart device app' protocol that communicates with calibre wireless server.
    More details can be found at calibre/devices/smart_device_app/driver.py.
--]]

local BD = require("ui/bidi")
local CalibreExtensions = require("extensions")
local CalibreMetadata = require("metadata")
local CalibreSearch = require("search")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local FFIUtil = require("ffi/util")
local InputDialog = require("ui/widget/inputdialog")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local ReadCollection = require("readcollection")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local rapidjson = require("rapidjson")
local sha = require("ffi/sha2")
local util = require("util")
local _ = require("gettext")
local T = FFIUtil.template

require("ffi/zeromq_h")

-- calibre broadcast ports used to find calibre server
local BROADCAST_PORTS = {54982, 48123, 39001, 44044, 59678}
-- calibre companion local port
local COMPANION_PORT = 8134
-- requests opcodes
local OPCODES = {
    OK                        = 0,
    SET_CALIBRE_DEVICE_INFO   = 1,
    SET_CALIBRE_DEVICE_NAME   = 2,
    GET_DEVICE_INFORMATION    = 3,
    TOTAL_SPACE               = 4,
    FREE_SPACE                = 5,
    GET_BOOK_COUNT            = 6,
    SEND_BOOKLISTS            = 7,
    SEND_BOOK                 = 8,
    GET_INITIALIZATION_INFO   = 9,
    BOOK_DONE                 = 11,
    NOOP                      = 12,
    DELETE_BOOK               = 13,
    GET_BOOK_FILE_SEGMENT     = 14,
    GET_BOOK_METADATA         = 15,
    SEND_BOOK_METADATA        = 16,
    DISPLAY_MESSAGE           = 17,
    CALIBRE_BUSY              = 18,
    SET_LIBRARY_INFO          = 19,
    ERROR                     = 20,
    GET_COLLECTIONS           = 21,
    UPDATE_COLLECTIONS        = 22,
}

-- Mark some strings for translation.
-- luacheck: push ignore 511
if false then
    -- @translators tcp socket error on host:port
    _("no route to host")
    -- @translators tcp socket error on host:port
    _("host not found")
    -- @translators tcp socket error on host:port
    _("connection refused")
    -- @translators tcp socket error on host:port
    _("timeout")
    -- @translators tcp socket error on host:port
    _("closed")
    -- @translators calibre server address type
    _("discovered")
    -- @translators calibre server address type
    _("specified")
    -- @translators calibre connection error
    _("handshake timeout")
    -- @translators calibre connection error
    _("invalid password")
end
-- luacheck: pop

-- Supported formats list.
local extensions = CalibreExtensions:get()

-- Get all the required lengths of all extensions.
-- In calibre 9.14, this length is the amount protected against being shortend at the end of the path
-- and is defined as "dotless extension".
local function getExtensionPathLengths()
    local t = {}
    for _, v in ipairs(extensions) do
        -- Set the required length to length of the actual extension.
        t[v] = string.len(v)
    end
    return t
end
local extension_path_lengths = getExtensionPathLengths()

-- Validates a peer-supplied lpath: relative, no traversal/Windows syntax/NUL, and a supported extension when check_extension is set.
local function isSafeLpath(lpath, check_extension)
    if type(lpath) ~= "string" or lpath == "" or lpath:find("\0", 1, true) then
        return false
    end
    if lpath:sub(1, 1) == "/" or lpath:find("\\", 1, true) or lpath:match("^%a:") then
        return false
    end
    local filename
    for component in lpath:gmatch("[^/]+") do
        if component == ".." then
            return false
        end
        filename = component
    end
    if not filename then
        return false
    end
    if check_extension then
        local ext = filename:match("%.([^%.]+)$")
        return ext ~= nil and extension_path_lengths[ext:lower()] or false
    end
    return true
end

-- get real free space on disk or fallback to 1GB
local function getFreeSpace(dir)
    return util.diskUsage(dir).available or 1024 * 1024 * 1024
end

-- update the view of the dir if we are currently browsing it.
local function updateDir(dir)
    local FileManager = require("apps/filemanager/filemanager")
    local fc = FileManager.instance and FileManager.instance.file_chooser
    if fc and fc.path == dir then
        fc:refreshPath()
    end
end

local CalibreWireless = WidgetContainer:extend{
    id = "KOReader",
    model = require("device").model,
    version = require("version"):getCurrentRevision(),
    calibre = nil, -- hash
}

function CalibreWireless:init()
    self.calibre = {}
end

local function find_calibre_server()
    local socket = require("socket")
    local udp = socket.udp4()
    udp:setoption("broadcast", true)
    udp:setsockname("*", COMPANION_PORT)
    udp:settimeout(3)
    for _, port in ipairs(BROADCAST_PORTS) do
        -- broadcast anything to calibre ports and listen to the reply
        local _, err = udp:sendto("hello", "255.255.255.255", port)
        if not err then
            local dgram, host = udp:receivefrom()
            if dgram and host then
                -- replied diagram has greet message from calibre and calibre hostname
                -- calibre opds port and calibre socket port we will later connect to
                local _, _, replied_port = dgram:match("calibre wireless device client %(on (.-)%);(%d+),(%d+)$")
                udp:close()
                return host, replied_port
            end
        end
    end
    udp:close()
end

local function check_host_port(host, port)
    local socket = require("socket")
    -- luacheck: ignore 311
    local ok, err = socket.dns.getaddrinfo(host)
    if not ok then
        return false, "host not found"
    end
    local ip = ok[1].addr
    local tcp = socket.tcp()
    tcp:settimeout(5)
    -- In case of error, the method returns nil followed by a string
    -- describing the error. In case of success, the method returns 1.
    ok, err = tcp:connect(ip, port)
    tcp:close()
    return ok, err
end

-- Standard JSON/control opcodes receive callback
function CalibreWireless:JSONReceiveCallback()
    -- NOTE: Closure trickery because we need a reference to *this* self *inside* the callback,
    --       which will be called as a function from another object (namely, StreamMessageQueue).
    local this = self
    return function(t)
        local data = table.concat(t)
        this:onReceiveJSON(data)
    end
end

function CalibreWireless:initCalibreMQ(host, port)
    local StreamMessageQueue = require("ui/message/streammessagequeue")
    if self.calibre_socket == nil then
        self.calibre_socket = StreamMessageQueue:new{
            host = host,
            port = port,
            receiveCallback = self:JSONReceiveCallback(),
        }
        self.calibre_socket:start()
        UIManager:insertZMQ(self.calibre_socket)
    end
end

function CalibreWireless:setInboxDir(cb)
    local force_chooser_dir
    if Device:isAndroid() then
        force_chooser_dir = Device.home_dir
    end

    require("ui/downloadmgr"):new{
        onConfirm = function(inbox)
            local driver = CalibreMetadata:getDeviceInfo(inbox, "device_name")
            local warning = function()
                if not driver then return end
                return not driver:lower():match("koreader") and not driver:lower():match("folder")
            end
            local save_and_cb = function()
                logger.info("set inbox directory", inbox)
                G_reader_settings:saveSetting("inbox_dir", inbox)
                if cb then
                    cb(inbox)
                end
            end
            -- probably not a good idea to mix calibre drivers because
            -- their default settings usually don't match (lpath et al)
            if warning() then
                UIManager:show(ConfirmBox:new{
                    text = T(_([[This folder is already initialized as a %1.

Mixing calibre libraries is not recommended unless you know what you're doing.

Do you want to continue? ]]), driver),

                    ok_text = _("Continue"),
                    ok_callback = save_and_cb
                })
            else
                save_and_cb()
            end
        end,
    }:chooseDir(force_chooser_dir)
end

function CalibreWireless:connect()
    if self.calibre_socket ~= nil then
        return
    end

    -- Ensure we're running in a coroutine.
    local co = coroutine.running()
    if not co then
        Trapper:wrap(function() self:connect() end)
        return
    end
    local re = function(res) coroutine.resume(co, res) end

    -- Setup inbox directory.
    local inbox_dir = G_reader_settings:readSetting("inbox_dir")
    if not inbox_dir or lfs.attributes(inbox_dir, "mode") ~= "directory" then
        self:setInboxDir(re)
        inbox_dir = coroutine.yield()
    end

    -- Ensure network is online.
    if NetworkMgr:willRerunWhenConnected(re) then
        coroutine.yield()
        if not NetworkMgr:isConnected() then
            return
        end
    end

    local address_type, host, port, ok, err

    -- Setup server address.
    local calibre_url = G_reader_settings:readSetting("calibre_wireless_url")
    if calibre_url then
        host, port = calibre_url["address"], calibre_url["port"]
        address_type = "specified"
        ok = true
    else
        logger.info("calibre: searching for a server")
        Trapper:info(_("Searching for a calibre server… (tap to cancel)"))
        ok, host, port = Trapper:dismissableRunInSubprocess(find_calibre_server)
        if not ok then
            -- Canceled.
            return
        end
        if not host or not port then
            Trapper:info(_("Couldn't discover a calibre instance on the local network"))
            return
        end
        address_type = "discovered"
    end

    local server_info = BD.ltr(T("%1:%2", host, port))

    -- Yield for `timeout` seconds, return:
    -- - `true` if resumed because of some server activity
    -- - `false` on abort / cancelation / disconnection
    -- - `nil` on timeout
    local resume_in = function(timeout)
        UIManager:scheduleIn(timeout, re)
        local result = coroutine.yield()
        UIManager:unschedule(re)
        return result
    end

    if ok then
        -- Start connection.
        logger.info(string.format("calibre: connecting to %s:%s (%s)", host, port, address_type))
        -- @translators %1: address (host:port), %2: address type (discovered, specified, unavailable)
        Trapper:info(T(_("Connecting to calibre server at %1 (%2, tap to cancel)"), server_info, _(address_type)))
        self.re = re
        self.invalid_password = false
        self.disconnected_by_server = false
        if pcall(self.initCalibreMQ, self, host, port) then
            CalibreMetadata:init(inbox_dir)
            -- And wait for initial requests: GET_INITIALIZATION_INFO, followed by
            -- GET_DEVICE_INFORMATION (or a specific DISPLAY_MESSAGE on password error).
            for _, timeout in ipairs{5, 1} do
                ok = resume_in(timeout)
                if not ok then
                    break
                end
            end
        else
            ok = nil
        end
        if ok == false then
            -- Connection was canceled by the user.
            self:disconnect(true)
            return
        end
        if self.invalid_password then
            ok, err = false, "invalid password"
        elseif not ok then
            -- Manually open a TCP connection to get a more informative error.
            ok, err = check_host_port(host, port)
            if ok then
                ok, err = false, "handshake timeout"
            else
                err = err:lower()
            end
        end
    end

    if not ok then
        logger.warn("calibre: connection failed,", err)
        -- @translators %1: address (host:port), %2: error
        Trapper:info(T(_("Cannot connect to calibre server at %1 (%2)"), server_info, _(err)))
        self:disconnect(not self.invalid_password)
        return
    end

    Trapper:clear()

    logger.info("calibre: connected")

    -- Heartbeat monitoring…
    while ok and not self.disconnected_by_server do
        ok = resume_in(5 * 60)
    end

    local msg
    if self.disconnected_by_server then
        logger.info("disconnected by calibre")
        msg = _("Disconnected by calibre")
    elseif ok == nil then
        logger.info("calibre: no activity")
        msg = _("Disconnected from calibre (no activity)")
    end
    if msg then
        UIManager:show(InfoMessage:new{ text = msg, timeout = 2 })
        self:disconnect(not self.disconnected_by_server)
    end

end

function CalibreWireless:disconnect(no_parting_noop)
    if self.calibre_socket == nil then
        return
    end
    logger.info("calibre: disconnecting")

    self.re(false)
    self.re = nil

    if not no_parting_noop then
        self:sendJsonData('NOOP', {})
    end

    UIManager:removeZMQ(self.calibre_socket)
    self.calibre_socket:stop()
    self.calibre_socket = nil
    self.invalid_password = false
    self.disconnected_by_server = false

    CalibreMetadata:clean()

    -- Assume the library content was modified, as such, invalidate our Search metadata cache.
    CalibreSearch:invalidateCache()
end

function CalibreWireless:reconnect()
    -- to use when something went wrong and we aren't in sync with calibre
    FFIUtil.sleep(1)
    self:disconnect()
    FFIUtil.sleep(1)
    self:connect()
end

function CalibreWireless:onReceiveJSON(data)
    self.buffer = (self.buffer or "") .. (data or "")
    --logger.info("data buffer", self.buffer)
    -- messages from calibre stream socket are encoded in JSON strings like this
    -- 34[0, {"key0":value, "key1": value}]
    -- the JSON string has a leading length string field followed by the actual
    -- JSON data in which the first element is always the operator code which can
    -- be looked up in the opcodes dictionary
    while self.buffer ~= nil do
        --logger.info("buffer", self.buffer)
        local index = self.buffer:find('%[') or 1
        local size = tonumber(self.buffer:sub(1, index - 1))
        local json_data
        if size and #self.buffer >= index - 1 + size then
            json_data = self.buffer:sub(index, index - 1 + size)
            --logger.info("json_data", json_data)
            -- reset buffer to nil if all buffer is copied out to json data
            self.buffer = self.buffer:sub(index + size)
            --logger.info("new buffer", self.buffer)
        -- data is not complete which means there are still missing data not received
        else
            return
        end
        local json, err = rapidjson.decode(json_data)
        if json then
            --logger.dbg("received json table", json)
            local opcode = json[1]
            local arg = json[2]
            if opcode == OPCODES.GET_INITIALIZATION_INFO then
                self:getInitInfo(arg)
            elseif opcode == OPCODES.GET_DEVICE_INFORMATION then
                self:getDeviceInfo(arg)
            elseif opcode == OPCODES.SET_CALIBRE_DEVICE_INFO then
                self:setCalibreInfo(arg)
            elseif opcode == OPCODES.FREE_SPACE then
                self:getFreeSpace(arg)
            elseif opcode == OPCODES.SET_LIBRARY_INFO then
                self:setLibraryInfo(arg)
            elseif opcode == OPCODES.GET_BOOK_COUNT then
                self:getBookCount(arg)
            elseif opcode == OPCODES.SEND_BOOK then
                self:sendBook(arg)
            elseif opcode == OPCODES.SEND_BOOK_METADATA then
                self:sendBookMetadata(arg)
            elseif opcode == OPCODES.DELETE_BOOK then
                self:deleteBook(arg)
            elseif opcode == OPCODES.GET_BOOK_FILE_SEGMENT then
                self:sendToCalibre(arg)
            elseif opcode == OPCODES.DISPLAY_MESSAGE then
                self:serverFeedback(arg)
            elseif opcode == OPCODES.GET_COLLECTIONS then
                self:getCollections(arg)
            elseif opcode == OPCODES.UPDATE_COLLECTIONS then
                self:updateCollections(arg)
            elseif opcode == OPCODES.NOOP then
                self:noop(arg)
            end
            self.re(true)
        else
            logger.warn("failed to decode json data", err)
        end
    end
end

function CalibreWireless:sendJsonData(opname, data)
    local json, err = rapidjson.encode(rapidjson.array({OPCODES[opname], data}))
    if json then
        -- length of json data should be before the real json data
        self.calibre_socket:send(tostring(#json)..json)
    else
        logger.warn("failed to encode json data", err)
    end
end

function CalibreWireless:getInitInfo(arg)
    logger.dbg("GET_INITIALIZATION_INFO", arg)
    local s = ""
    for i, v in ipairs(arg.calibre_version) do
        if i == #arg.calibre_version then
            s = s .. v
        else
            s = s .. v .. "."
        end
    end
    self.calibre.version = arg.calibre_version
    self.calibre.version_string = s
    local getPasswordHash = function()
        local password = G_reader_settings:readSetting("calibre_wireless_password")
        local challenge = arg.passwordChallenge
        if password and challenge then
            return sha.sha1(password..challenge)
        else
            return ""
        end
    end

    local init_info = {
        appName = self.id,
        acceptedExtensions = extensions,
        cacheUsesLpaths = true,
        canAcceptLibraryInfo = true,
        canDeleteMultipleBooks = true,
        canReceiveBookBinary = true,
        canSendOkToSendbook = true,
        canStreamBooks = true,
        canStreamMetadata = true,
        canUseCachedMetadata = true,
        ccVersionNumber = self.version,
        coverHeight = 240,
        deviceKind = self.model,
        deviceName = T("%1 (%2)", self.id, self.model),
        extensionPathLengths = extension_path_lengths,
        passwordHash = getPasswordHash(),
        maxBookContentPacketLen = 4096,
        useUuidFileNames = false,
        versionOK = true,
    }
    self:sendJsonData('OK', init_info)
end

function CalibreWireless:setPassword()
    local function passwordCheck(p)
        local t = type(p)
        if t == "number" or (t == "string" and p:match("%S")) then
            return true
        end
        return false
    end
    local password_dialog
    password_dialog = InputDialog:new{
        title = _("Set a password for calibre wireless server"),
        input = G_reader_settings:readSetting("calibre_wireless_password") or "",
        buttons = {{
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(password_dialog)
                end,
            },
            {
                text = _("Set password"),
                callback = function()
                    local pass = password_dialog:getInputText()
                    if passwordCheck(pass) then
                        G_reader_settings:saveSetting("calibre_wireless_password", pass)
                    else
                        G_reader_settings:delSetting("calibre_wireless_password")
                    end
                    UIManager:close(password_dialog)
                end,
            },
        }},
    }
    UIManager:show(password_dialog)
    password_dialog:onShowKeyboard()
end

function CalibreWireless:getDeviceInfo(arg)
    logger.dbg("GET_DEVICE_INFORMATION", arg)
    local device_info = {
        device_info = {
           device_store_uuid = CalibreMetadata.drive.device_store_uuid,
           device_name = T("%1 (%2)", self.id, self.model),
        },
        version  = self.version,
        device_version = self.version,
    }
    self:sendJsonData('OK', device_info)
end

function CalibreWireless:setCalibreInfo(arg)
    logger.dbg("SET_CALIBRE_DEVICE_INFO", arg)
    CalibreMetadata:saveDeviceInfo(arg)
    self:sendJsonData('OK', {})
end

function CalibreWireless:getFreeSpace(arg)
    logger.dbg("FREE_SPACE", arg)
    local free_space = {
        free_space_on_device = getFreeSpace(G_reader_settings:readSetting("inbox_dir")),
    }
    self:sendJsonData('OK', free_space)
end

function CalibreWireless:setLibraryInfo(arg)
    logger.dbg("SET_LIBRARY_INFO", arg)
    self:sendJsonData('OK', {})
end

function CalibreWireless:getBookCount(arg)
    logger.dbg("GET_BOOK_COUNT", arg)
    local books = {
        willStream = true,
        willScan = true,
        count = #CalibreMetadata.books,
    }
    self:sendJsonData('OK', books)
    for index, _ in ipairs(CalibreMetadata.books) do
        local book = CalibreMetadata:getBookId(index)
        logger.dbg(string.format("sending book id %d/%d", index, #CalibreMetadata.books))
        self:sendJsonData('OK', book)
    end
end

function CalibreWireless:noop(arg)
    logger.dbg("NOOP", arg)
    -- calibre wants to close the socket, time to disconnect
    if arg.ejecting then
        self:sendJsonData('OK', {})
        self.disconnected_by_server = true
        return
    end
    -- calibre announces the count of books that need more metadata
    if arg.count then
        self.pending = arg.count
        self.current = 1
        return
    end
    -- calibre requests more metadata for a book by its index
    if arg.priKey then
        local book = CalibreMetadata:getBookMetadata(arg.priKey)
        if book and CalibreMetadata.new_books[book.lpath] then
            -- _new_book_ makes calibre fetch the file, read its metadata and send it back with
            -- SEND_BOOK_METADATA, which replaces this entry. Sent as a copy: the stored entry stays as is.
            local copy = { _new_book_ = true }
            for k, v in pairs(book) do
                copy[k] = v
            end
            book = rapidjson.object(copy)
        end
        logger.dbg(string.format("sending book metadata %d/%d", self.current, self.pending))
        self:sendJsonData('OK', book)
        if self.current == self.pending then
            self.current = nil
            self.pending = nil
            return
        end
        self.current = self.current + 1
        return
    end
    -- keep-alive NOOP
    self:sendJsonData('OK', {})
end

function CalibreWireless:sendBook(arg)
    logger.dbg("SEND_BOOK", arg)
    local inbox_dir = G_reader_settings:readSetting("inbox_dir")
    -- Refuse anything that could escape the inbox: calibre >= 4.18 understands
    -- ERROR replies, older versions are told via the UI, and their file content
    -- is simply discarded below.
    local refuse = function(msg)
        logger.warn("calibre:", msg)
        if self:isCalibreAtLeast(4, 18, 0) then
            -- report the error back to calibre
            self:sendJsonData('ERROR', {message = msg})
            return true
        else
            -- report the error in the client
            UIManager:show(InfoMessage:new{
                text = msg,
                timeout = 2,
            })
            self.error_on_copy = true
            return false
        end
    end

    local filename
    local fits = false
    local to_write_bytes = tonumber(arg.length) or 0
    local this_book = tonumber(arg.thisBook) or 0
    local total_books = tonumber(arg.totalBooks) or 0
    local calibre_device = self
    local calibre_socket = self.calibre_socket
    local outfile

    if not isSafeLpath(arg.lpath, true) then
        if refuse(T(_("Can't receive file %1/%2: %3\nInvalid file name"), this_book + 1, total_books, BD.filepath(arg.lpath or ""))) then
            return
        end
    elseif type(arg.metadata) ~= "table" then
        if refuse(T(_("Can't receive file %1/%2: %3\nInvalid book metadata"), this_book + 1, total_books, BD.filepath(arg.lpath or ""))) then
            return
        end
    elseif not inbox_dir or lfs.attributes(inbox_dir, "mode") ~= "directory" then
        if refuse(T(_("Can't receive file %1/%2: %3\nInbox directory not found"), this_book + 1, total_books, BD.filepath(arg.lpath))) then
            return
        end
    else
        filename = inbox_dir .. "/" .. arg.lpath
        fits = getFreeSpace(inbox_dir) >= (to_write_bytes + 128 * 1024)
        if fits then
            logger.dbg("write to file", filename)
            local dir = util.splitFilePathName(filename)
            if dir == "" then
                dir = inbox_dir
            end
            util.makePath(dir)
            -- Containment check: the directory we are about to write into must
            -- resolve inside the inbox, protecting against symlinked components.
            local real_dir, real_inbox = FFIUtil.realpath(dir), FFIUtil.realpath(inbox_dir)
            if real_dir and real_inbox then
                real_dir = real_dir:gsub("\\", "/"):gsub("/+$", "")
                real_inbox = real_inbox:gsub("\\", "/"):gsub("/+$", "")
            end
            local contained = real_dir and real_inbox
                and (real_dir == real_inbox or real_dir:sub(1, #real_inbox + 1) == real_inbox .. "/")
            if not contained then
                logger.warn("calibre: refusing to receive file outside of inbox", filename)
                if refuse(T(_("Can't receive file %1/%2: %3\nPath is outside of the inbox directory"), this_book + 1, total_books, BD.filepath(arg.lpath))) then
                    return
                end
                fits = false
            else
                outfile = io.open(filename, "wb")
                if not outfile then
                    logger.warn("calibre: cannot open file for writing", filename)
                    if refuse(T(_("Can't receive file %1/%2: %3\nCannot write file"), this_book + 1, total_books, BD.filepath(arg.lpath))) then
                        return
                    end
                    fits = false
                end
            end
        else
            if refuse(T(_("Can't receive file %1/%2: %3\nNo space left on device"), this_book + 1, total_books, BD.filepath(filename))) then
                return
            end
        end
    end
    -- switching to raw data receiving mode
    self.calibre_socket.receiveCallback = function(t)
        local data = table.concat(t)
        --logger.info("receive file data", #data)
        --logger.info("Memory usage KB:", collectgarbage("count"))
        local to_write_data = data:sub(1, to_write_bytes)
        if fits then
            outfile:write(to_write_data)
        end
        to_write_bytes = to_write_bytes - #to_write_data
        if to_write_bytes == 0 then
            if fits then
                -- close file as all file data is received and written to local storage
                outfile:close()
                logger.dbg("complete writing file", filename)
                -- add book to local database/table
                -- pin the lpath we validated and wrote to, calibre's metadata may differ
                arg.metadata.lpath = arg.lpath
                CalibreMetadata:addBook(arg.metadata)
                -- Create collections from Calibre tags
                if G_reader_settings:isTrue("calibre_collections_from_tags") then
                    local tags = arg.metadata.tags
                    if tags and #tags > 0 then
                        local ReadCollection = require("readcollection")
                        local file_path = inbox_dir .. "/" .. arg.metadata.lpath
                        local updated_collections = {}
                        -- Sort tags alphabetically before creating collections
                        local sorted_tags = {}
                        for _, tag in ipairs(tags) do
                            table.insert(sorted_tags, tag)
                        end
                        table.sort(sorted_tags, function(a, b)
                            return FFIUtil.strcoll(a, b)
                        end)
                        for _, tag in ipairs(sorted_tags) do
                            if not ReadCollection.coll[tag] then
                                ReadCollection:addCollection(tag)
                            end
                            if not ReadCollection:isFileInCollection(file_path, tag) then
                                ReadCollection:addItem(file_path, tag)
                                updated_collections[tag] = true
                            end
                        end
                        if next(updated_collections) then
                            ReadCollection:write(updated_collections)
                        end
                    end
                end
                UIManager:show(InfoMessage:new{
                    text = T(_("Received file %1/%2: %3"),
                        this_book + 1, total_books, BD.filepath(filename)),
                    timeout = 2,
                })
                CalibreMetadata:saveBookList()
                updateDir(inbox_dir)
            end
            -- switch back to JSON data receiving mode
            calibre_socket.receiveCallback = calibre_device:JSONReceiveCallback()
            -- if calibre sends multiple files there may be leftover JSON data
            calibre_device.buffer = data:sub(#to_write_data + 1) or ""
            --logger.info("device buffer", calibre_device.buffer)
            if calibre_device.buffer ~= "" then
                -- since data is already copied to buffer
                -- onReceiveJSON parameter should be nil
                calibre_device:onReceiveJSON()
            end
        end
        self.re(true)
    end
    self:sendJsonData('OK', {})
    -- end of the batch
    if (this_book + 1) == total_books then
        if not self.error_on_copy then return end
        self.error_on_copy = nil
        UIManager:show(ConfirmBox:new{
            text = T(_("Insufficient disk space.\n\ncalibre %1 will report all books as in device. This might lead to errors. Please reconnect to get updated info"),
                self.calibre.version_string),
            ok_text = _("Reconnect"),
            ok_callback = function()
                -- send some info to avoid harmless but annoying exceptions in calibre
                self:getFreeSpace()
                self:getBookCount()
                -- scheduled because it blocks!
                UIManager:scheduleIn(1, function()
                    self:reconnect()
                end)
            end,
        })
    end
end

function CalibreWireless:sendBookMetadata(arg)
    logger.dbg("SEND_BOOK_METADATA", arg)

    CalibreMetadata:updateBook(arg.data)

    if (arg.index + 1) == arg.count then
        CalibreMetadata:saveBookList()
    end
end

function CalibreWireless:deleteBook(arg)
    logger.dbg("DELETE_BOOK", arg)
    self:sendJsonData('OK', {})
    local inbox_dir = G_reader_settings:readSetting("inbox_dir")
    if not inbox_dir or type(arg.lpaths) ~= "table" then return end
    -- remove all books requested by calibre
    local titles = ""
    for i, v in ipairs(arg.lpaths) do
        local book_uuid, index = CalibreMetadata:getBookUuid(v)
        if not index then
            logger.warn("requested to delete a book no longer on device", arg.lpaths[i])
        elseif not isSafeLpath(v) then
            -- Do not let a malformed request delete anything outside of the inbox.
            logger.warn("requested to delete a book with an unsafe path", v)
        else
            titles = titles .. "\n" .. CalibreMetadata.books[index].title
            util.removeFile(inbox_dir.."/"..v)
            CalibreMetadata:removeBook(v)
            -- Remove from collections
            if G_reader_settings:isTrue("calibre_collections_from_tags") then
                local ReadCollection = require("readcollection")
                local file_path = inbox_dir .. "/" .. v
                ReadCollection:removeItem(file_path) -- removes from all collections
            end
        end
        self:sendJsonData('OK', { uuid = book_uuid })
        -- do things once at the end of the batch
        if i == #arg.lpaths then
            local msg
            if i == 1 then
                msg = T(_("Deleted file: %1"), BD.filepath(arg.lpaths[1]))
            else
                msg = T(_("Deleted %1 files in %2:\n %3"),
                    #arg.lpaths, BD.filepath(inbox_dir), titles)
            end
            UIManager:show(InfoMessage:new{
                text = msg,
                timeout = 2,
            })
            CalibreMetadata:saveBookList()
            updateDir(inbox_dir)
        end
    end
end

function CalibreWireless:syncCollectionsFromTags()
    local inbox_dir = G_reader_settings:readSetting("inbox_dir")
    if not inbox_dir then
        UIManager:show(InfoMessage:new{
            text = _("Please set an inbox folder first."),
        })
        return
    end

    CalibreMetadata:init(inbox_dir)
    local ReadCollection = require("readcollection")
    local count = 0
    local updated_collections = {}

    -- First pass: gather all unique tags and sort them alphabetically
    local all_tags = {}
    local seen_tags = {}
    for _, book in ipairs(CalibreMetadata.books) do
        local tags = book.tags
        if tags then
            for _, tag in ipairs(tags) do
                if not seen_tags[tag] then
                    seen_tags[tag] = true
                    table.insert(all_tags, tag)
                end
            end
        end
    end
    table.sort(all_tags, function(a, b)
        return FFIUtil.strcoll(a, b)
    end)

    -- Create collections in alphabetical order
    for _, tag in ipairs(all_tags) do
        if not ReadCollection.coll[tag] then
            ReadCollection:addCollection(tag)
        end
    end

    -- Second pass: add books to collections
    for _, book in ipairs(CalibreMetadata.books) do
        local tags = book.tags
        if tags and #tags > 0 then
            local file_path = inbox_dir .. "/" .. book.lpath
            -- Only process if file exists
            if lfs.attributes(file_path, "mode") == "file" then
                for _, tag in ipairs(tags) do
                    if not ReadCollection:isFileInCollection(file_path, tag) then
                        ReadCollection:addItem(file_path, tag)
                        updated_collections[tag] = true
                        count = count + 1
                    end
                end
            end
        end
    end

    if next(updated_collections) then
        ReadCollection:write(updated_collections)
    end

    UIManager:show(InfoMessage:new{
        text = count > 0
            and T(_("Added %1 book(s) to collections."), count)
            or _("No new books to add to collections."),
    })
end

function CalibreWireless:serverFeedback(arg)
    logger.dbg("DISPLAY_MESSAGE", arg)
    -- here we only care about password errors
    if arg.messageKind == 1 then
        self.invalid_password = true
    end
end

function CalibreWireless:sendToCalibre(arg)
    logger.dbg("GET_BOOK_FILE_SEGMENT", arg)
    local inbox_dir = G_reader_settings:readSetting("inbox_dir")
    if not inbox_dir or not isSafeLpath(arg.lpath) then
        self:sendJsonData("NOOP", {})
        return
    end
    local path = inbox_dir .. "/" .. arg.lpath

    local file_size = lfs.attributes(path, "size")
    if not file_size then
        self:sendJsonData("NOOP", {})
        return
    end

    local file = io.open(path, "rb")
    if not file then
        self:sendJsonData("NOOP", {})
        return
    end

    self:sendJsonData("OK", { fileLength = file_size })

    while true do
        local data = file:read(4096)
        if not data then break end
        self.calibre_socket:send(data)
    end

    file:close()
end

function CalibreWireless:isCalibreAtLeast(x, y, z)
    local v = self.calibre and self.calibre.version
    -- Unknown version (e.g., no handshake yet): be conservative.
    if type(v) ~= "table" or type(v[1]) ~= "number" then
        return false
    end
    local function semanticVersion(a, b, c)
        return ((a * 100000) + (b * 1000)) + c
    end
    return semanticVersion(v[1], v[2] or 0, v[3] or 0) >= semanticVersion(x, y, z)
end

function CalibreWireless:getCollections(arg)
    local collections = {}
    for collection_name, collection in pairs(ReadCollection.coll) do
        local files = rapidjson.array()
        for file in pairs(collection) do
            table.insert(files, FFIUtil.basename(file))
        end
        collections[collection_name] = files
    end

    self:sendJsonData("OK", {collections = collections})
end

function CalibreWireless:updateCollections(arg)
    if not arg or type(arg) ~= "table" then
        logger.warn("CalibreWireless: invalid UPDATE_COLLECTIONS payload")
        return
    end

    local inbox_dir = G_reader_settings:readSetting("inbox_dir")
    if not inbox_dir or lfs.attributes(inbox_dir, "mode") ~= "directory" then
        logger.warn("CalibreWireless: inbox directory not available")
        return
    end

    local updated_collections = {}

    -- Remove collections first so that membership changes cannot recreate
    -- a collection which Calibre explicitly wants removed.
    if arg.remove_collections then
        for _, coll_name in ipairs(arg.remove_collections) do
            if ReadCollection.coll[coll_name] then
                ReadCollection:removeCollection(coll_name)
                updated_collections[coll_name] = true
            end
        end
    end

    -- Explicit collection additions are needed for empty collections.
    if arg.add_collections then
        for _, coll_name in ipairs(arg.add_collections) do
            if not ReadCollection.coll[coll_name] then
                ReadCollection:addCollection(coll_name)
                updated_collections[coll_name] = true
            end
        end
    end

    -- Add individual book memberships using the basename from the protocol.
    if arg.add then
        for coll_name, files in pairs(arg.add) do
            local coll = ReadCollection.coll[coll_name]
            if coll then
                for _, basename in ipairs(files) do
                    if type(basename) == "string" and isSafeLpath(basename, true)
                    then
                        local file = inbox_dir .. "/" .. basename
                        if lfs.attributes(file, "mode") == "file" and not ReadCollection:isFileInCollection(file, coll_name)
                        then
                            ReadCollection:addItem(file, coll_name)
                            updated_collections[coll_name] = true
                        end
                    else
                        logger.warn("CalibreWireless: refusing unsafe collection member:", tostring(basename))
                    end
                end
            else
                logger.warn("CalibreWireless: collection missing for add:", coll_name)
            end
        end
    end

    -- Remove individual book memberships by matching the basename.
    if arg.remove then
        for coll_name, files in pairs(arg.remove) do
            local coll = ReadCollection.coll[coll_name]
            if coll then
                for _, basename in ipairs(files) do
                    if type(basename) == "string" then
                        local paths_to_remove = {}
                        for path in pairs(coll) do
                            if FFIUtil.basename(path) == basename then
                                table.insert(paths_to_remove, path)
                            end
                        end
                        for _, path in ipairs(paths_to_remove) do
                            if ReadCollection:removeItem(path, coll_name, true) then
                                updated_collections[coll_name] = true
                            end
                        end
                    end
                end
            else
                logger.warn("CalibreWireless: collection missing for remove:", coll_name)
            end
        end
    end

    if next(updated_collections) then
        ReadCollection:write(updated_collections)
    end

    self:sendJsonData("OK", {})
end

return CalibreWireless
