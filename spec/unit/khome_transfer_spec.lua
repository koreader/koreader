describe("khome Wi-Fi transfer", function()
    local Transfer, Page, lfs, socket, sha2
    local tmp_root
    local dir_count = 0
    local TOKEN = "0123456789ABCDEF"

    -- A fresh, empty folder under our temporary root.
    local function newDir()
        dir_count = dir_count + 1
        local dir = string.format("%s/d%d", tmp_root, dir_count)
        assert(lfs.mkdir(dir))
        return dir
    end

    local function listDir(dir)
        local names = {}
        for entry in lfs.dir(dir) do
            if entry ~= "." and entry ~= ".." then names[#names + 1] = entry end
        end
        table.sort(names)
        return names
    end

    local function readFile(path)
        local f = assert(io.open(path, "rb"))
        local data = f:read("*a")
        f:close()
        return data
    end

    local function writeFile(path, data)
        local f = assert(io.open(path, "wb"))
        f:write(data)
        f:close()
    end

    local function newSession(opts)
        opts = opts or {}
        opts.dir = opts.dir or newDir()
        opts.token = opts.token or TOKEN
        opts.events = {}
        local events = opts.events
        opts.on_event = function(kind, info) events[#events + 1] = { kind = kind, info = info } end
        return Transfer.Session:new(opts)
    end

    -- Split raw response bytes into a list of { status, headers, body }.
    local function parseResponses(raw)
        local list = {}
        local pos = 1
        while pos <= #raw do
            local head_end = raw:find("\r\n\r\n", pos, true)
            if not head_end then break end
            local head = raw:sub(pos, head_end - 1)
            local response = { status = tonumber(head:match("^HTTP/1%.1 (%d+)")), headers = {} }
            for name, value in head:gmatch("\r\n([^:\r\n]+): ([^\r\n]*)") do
                response.headers[name:lower()] = value
            end
            local length = tonumber(response.headers["content-length"]) or 0
            response.body = raw:sub(head_end + 4, head_end + 3 + length)
            pos = head_end + 4 + #response.body
            list[#list + 1] = response
        end
        return list
    end

    -- Feed a whole request to a new connection (optionally in pieces of `piece` bytes).
    local function talk(session, request, piece)
        local conn = session:newConnection()
        local out = {}
        piece = piece or #request
        for i = 1, #request, piece do
            conn:feed(request:sub(i, i + piece - 1))
            out[#out + 1] = conn:takeOutput()
        end
        return parseResponses(table.concat(out)), conn
    end

    local function upload(name, body, opts)
        opts = opts or {}
        local lines = {
            string.format("%s /upload?name=%s%s HTTP/1.1", opts.method or "PUT", name, opts.query or ""),
            "Host: 192.168.1.23:8080",
        }
        if opts.token ~= false then lines[#lines + 1] = "X-Khome-Token: " .. (opts.token or TOKEN) end
        if opts.length ~= false then lines[#lines + 1] = "Content-Length: " .. (opts.length or #body) end
        for _, line in ipairs(opts.headers or {}) do lines[#lines + 1] = line end
        return table.concat(lines, "\r\n") .. "\r\n\r\n" .. body
    end

    setup(function()
        require("commonrequire")
        package.path = "plugins/khome.koplugin/?.lua;" .. package.path
        lfs = require("libs/libkoreader-lfs")
        socket = require("socket")
        sha2 = require("ffi/sha2")
        Transfer = require("khome_transfer")
        Page = require("khome_transfer_page")
        tmp_root = os.tmpname()
        os.remove(tmp_root)
        assert(lfs.mkdir(tmp_root))
    end)

    teardown(function()
        require("ffi/util").purgeDir(tmp_root)
    end)

    describe("file names", function()
        it("keeps ordinary and unicode names", function()
            local good = {
                ["Dune.epub"] = "Dune.epub",
                ["War and Peace (2nd ed.).pdf"] = "War and Peace (2nd ed.).pdf",
                ["Les Misérables.epub"] = "Les Misérables.epub",
                ["Война и мир.fb2"] = "Война и мир.fb2",
                ["三体.epub"] = "三体.epub",
                ["📚 Emoji.pdf"] = "📚 Emoji.pdf",
                ["UPPER.EPUB"] = "UPPER.EPUB",
                ["comic.cbz"] = "comic.cbz",
                ["novel.fb2.zip"] = "novel.fb2.zip",
                ["notes.txt"] = "notes.txt",
                ["C++ Primer.pdf"] = "C++ Primer.pdf",
            }
            for raw, expected in pairs(good) do
                assert.are.equal(expected, (Transfer.sanitizeFilename(raw)))
            end
        end)

        it("strips any folder and never keeps a separator", function()
            assert.are.equal("b.epub", (Transfer.sanitizeFilename("a/b.epub")))
            assert.are.equal("b.epub", (Transfer.sanitizeFilename("/abs/path/b.epub")))
            assert.are.equal("b.epub", (Transfer.sanitizeFilename("C:\\Users\\me\\b.epub")))
            assert.are.equal("b.epub", (Transfer.sanitizeFilename("a\\..x/b.epub")))
        end)

        it("refuses nasty names", function()
            local bad = {
                "", "..", ".", "/", "../../etc/passwd", "../x.epub", "..\\x.epub", "a/../b.epub",
                "/mnt/us/../../etc/shadow.epub", ".hidden.epub", "dir/.hidden.epub", ".epub", "..epub",
                "x.sh", "x.epub.sh", "run.py", "x.lua", "x", "epub", "x.exe", "x.zip", "x.sh.zip",
                "x.png", "x.jpg", "x.part", "x.epub.khome.part", "x.sdr",
                "evil\0.epub", "evil.epub\0.sh", "new\nline.epub", "tab\tname.epub", "esc\27[0m.epub",
                "del\127.epub", "c1\194\133.epub", "   ", " . ",
            }
            for _, raw in ipairs(bad) do
                local name, why = Transfer.sanitizeFilename(raw)
                assert.is_nil(name, "accepted: " .. raw:gsub("%c", "?"))
                assert.is_string(why)
            end
            assert.is_nil(Transfer.sanitizeFilename(nil))
            assert.is_nil(Transfer.sanitizeFilename(42))
            assert.is_nil(Transfer.sanitizeFilename({}))
        end)

        it("says why", function()
            assert.are.equal("type", select(2, Transfer.sanitizeFilename("x.sh")))
            assert.are.equal("dots", select(2, Transfer.sanitizeFilename("../x.epub")))
            assert.are.equal("control", select(2, Transfer.sanitizeFilename("evil\0.epub")))
            assert.are.equal("hidden", select(2, Transfer.sanitizeFilename(".hidden.epub")))
        end)

        it("replaces characters the drive can't store and tidies the ends", function()
            assert.are.equal("What_ Why_.epub", (Transfer.sanitizeFilename('What? Why*.epub')))
            assert.are.equal("a_b_c_d.pdf", (Transfer.sanitizeFilename('a:b"c|d.pdf')))
            assert.are.equal("spaces.epub", (Transfer.sanitizeFilename("  spaces .epub  ")))
            assert.are.equal("dots.epub", (Transfer.sanitizeFilename("dots...epub")))
        end)

        it("removes invisible direction marks that disguise a name", function()
            -- "evil<RLO>bupe.sh" would display as a book; it is still a script.
            assert.is_nil(Transfer.sanitizeFilename("evil\226\128\174bupe.sh"))
            assert.are.equal("evilhs.epub", (Transfer.sanitizeFilename("evil\226\128\174hs.epub")))
            assert.are.equal("zero.epub", (Transfer.sanitizeFilename("ze\226\128\139ro.epub")))
        end)

        it("repairs broken UTF-8", function()
            local name = Transfer.sanitizeFilename("bad\255byte.epub")
            assert.are.equal("bad_byte.epub", name)
        end)

        it("shortens very long names on a character boundary and keeps the type", function()
            local long = string.rep("a", 5000) .. ".epub"
            local name = Transfer.sanitizeFilename(long)
            assert.is_true(#name <= Transfer.MAX_NAME_BYTES)
            assert.are.equal(".epub", name:sub(-5))

            local cyrillic = string.rep("ж", 400) .. ".fb2.zip"
            name = Transfer.sanitizeFilename(cyrillic)
            assert.is_true(#name <= Transfer.MAX_NAME_BYTES)
            assert.are.equal(".fb2.zip", name:sub(-8))
            assert.are.equal(name, require("util").fixUtf8(name, "?"))
            assert.is_nil(name:find("?", 1, true))
        end)

        it("only offers types the reader can open, and never scripts", function()
            local accepted = {}
            for _, ext in ipairs(Transfer.acceptedExtensions()) do accepted[ext] = true end
            for _, ext in ipairs({ "epub", "pdf", "mobi", "fb2", "cbz", "djvu", "txt", "html", "docx", "rtf", "fb2.zip" }) do
                assert.is_true(accepted[ext], ext)
            end
            for _, ext in ipairs({ "sh", "py", "lua", "zip", "png", "jpg", "svg", "xml" }) do
                assert.is_nil(accepted[ext], ext)
                assert.is_false(Transfer.isBookName("x." .. ext))
            end
        end)
    end)

    describe("collisions", function()
        it("never reuses a name that exists or is on its way", function()
            local dir = newDir()
            assert.are.equal("Book.epub", Transfer.uniqueName(dir, "Book.epub"))
            writeFile(dir .. "/Book.epub", "1")
            assert.are.equal("Book (2).epub", Transfer.uniqueName(dir, "Book.epub"))
            writeFile(dir .. "/Book (2).epub", "2")
            assert.are.equal("Book (3).epub", Transfer.uniqueName(dir, "Book.epub"))
            -- An upload in progress reserves its name too.
            writeFile(dir .. "/Book (3).epub" .. Transfer.PART_SUFFIX, "3")
            assert.are.equal("Book (4).epub", Transfer.uniqueName(dir, "Book.epub"))
        end)

        it("numbers before a double ending", function()
            local taken = { ["/d/novel.fb2.zip"] = true }
            local name = Transfer.uniqueName("/d", "novel.fb2.zip", function(path) return taken[path] end)
            assert.are.equal("novel (2).fb2.zip", name)
        end)

        it("gives up instead of looping forever", function()
            assert.is_nil(Transfer.uniqueName("/d", "x.epub", function() return true end))
        end)
    end)

    describe("token", function()
        it("is 80 random bits in 16 unambiguous characters", function()
            local seen = {}
            for _ = 1, 50 do
                local token = Transfer.newToken()
                assert.are.equal(16, #token)
                assert.is_nil(token:find("[^0-9A-HJKMNP-TV-Z]"))
                assert.is_nil(seen[token])
                seen[token] = true
            end
        end)

        it("fails closed without a random source", function()
            local real = Transfer.randomBytes
            Transfer.randomBytes = function() return nil end
            local token = Transfer.newToken()
            Transfer.randomBytes = real
            assert.is_nil(token)
        end)

        it("formats as a code a person can type", function()
            assert.are.equal("0123-4567-89AB-CDEF", Transfer.formatCode(TOKEN))
        end)

        it("accepts the code however it is typed", function()
            assert.is_true(Transfer.checkToken(TOKEN, TOKEN))
            assert.is_true(Transfer.checkToken(TOKEN, "0123-4567-89ab-cdef"))
            assert.is_true(Transfer.checkToken(TOKEN, " o123 4567 89AB CDEF "))
            assert.is_true(Transfer.checkToken("0123456789ABCDE1", "o123456789abcdel"))
            assert.is_true(Transfer.checkToken("0123456789ABCDE1", "0123456789ABCDEI"))
        end)

        it("refuses everything else", function()
            assert.is_false(Transfer.checkToken(TOKEN, nil))
            assert.is_false(Transfer.checkToken(TOKEN, ""))
            assert.is_false(Transfer.checkToken(TOKEN, "0123456789ABCDE"))
            assert.is_false(Transfer.checkToken(TOKEN, "0123456789ABCDEF0"))
            assert.is_false(Transfer.checkToken(TOKEN, "1123456789ABCDEF"))
            assert.is_false(Transfer.checkToken(TOKEN, "0123456789ABCDEG"))
            assert.is_false(Transfer.checkToken(TOKEN, string.rep("0", 5000)))
            assert.is_false(Transfer.checkToken(TOKEN, 12345))
            assert.is_false(Transfer.checkToken("", ""))
            assert.is_false(Transfer.checkToken(nil, nil))
            assert.is_false(Transfer.checkToken("SHORT", "SHORT"))
        end)
    end)

    describe("target folder", function()
        local function dirs(list)
            local set = {}
            for _, d in ipairs(list) do set[d] = true end
            return function(path) return set[path] == true end
        end

        it("uses documents on a Kindle when it exists", function()
            assert.are.equal("/mnt/us/documents", Transfer.targetDir{
                home_dir = false, device_home = "/mnt/us", is_kindle = true,
                is_dir = dirs{ "/mnt/us", "/mnt/us/documents" },
            })
        end)

        it("uses the home folder itself when there is no documents folder", function()
            assert.are.equal("/mnt/us", Transfer.targetDir{
                home_dir = false, device_home = "/mnt/us", is_kindle = true, is_dir = dirs{ "/mnt/us" },
            })
        end)

        it("prefers the home folder the user chose", function()
            assert.are.equal("/mnt/us/Books", Transfer.targetDir{
                home_dir = "/mnt/us/Books/", device_home = "/mnt/us", is_kindle = true,
                is_dir = dirs{ "/mnt/us", "/mnt/us/documents", "/mnt/us/Books" },
            })
            assert.are.equal("/mnt/us/documents", Transfer.targetDir{
                home_dir = "/mnt/us/documents", device_home = "/mnt/us", is_kindle = true,
                is_dir = dirs{ "/mnt/us", "/mnt/us/documents", "/mnt/us/documents/documents" },
            })
        end)

        it("falls back to the device folder when the chosen one is gone", function()
            assert.are.equal("/mnt/us/documents", Transfer.targetDir{
                home_dir = "/mnt/us/gone", device_home = "/mnt/us", is_kindle = true,
                is_dir = dirs{ "/mnt/us", "/mnt/us/documents" },
            })
        end)

        it("doesn't look for documents on other devices", function()
            assert.are.equal("/home/me", Transfer.targetDir{
                home_dir = false, device_home = "/home/me", is_kindle = false,
                is_dir = dirs{ "/home/me", "/home/me/documents" },
            })
        end)

        it("returns nil when there is nowhere to save", function()
            assert.is_nil(Transfer.targetDir{
                home_dir = false, device_home = "/nowhere", is_kindle = true, is_dir = dirs{},
            })
        end)

        it("reads the real setting and device by default", function()
            local dir = newDir()
            local before = G_reader_settings:readSetting("home_dir")
            G_reader_settings:saveSetting("home_dir", dir)
            local chosen = Transfer.targetDir()
            if before then G_reader_settings:saveSetting("home_dir", before) else G_reader_settings:delSetting("home_dir") end
            assert.are.equal(dir, chosen)
        end)
    end)

    describe("request parser", function()
        it("parses the request line, query and headers", function()
            local req = assert(Transfer.parseHead(table.concat({
                "PUT /upload?name=My%20Book.epub&t=abc&empty=&flag HTTP/1.1",
                "Host: 192.168.1.23:8080",
                "content-LENGTH:   1234  ",
                "X-Khome-Token:\tsecret",
                "Accept: a",
                "Accept: b",
            }, "\r\n") .. "\r\n\r\n"))
            assert.are.equal("PUT", req.method)
            assert.are.equal("/upload", req.path)
            assert.are.equal("1.1", req.version)
            assert.are.equal("My Book.epub", req.query.name)
            assert.are.equal("abc", req.query.t)
            assert.are.equal("", req.query.empty)
            assert.are.equal("", req.query.flag)
            assert.are.equal("192.168.1.23:8080", req.headers.host)
            assert.are.equal(1234, req.content_length)
            assert.are.equal("secret", req.headers["x-khome-token"])
            assert.are.equal("a, b", req.headers.accept)
        end)

        it("decodes percent escapes but leaves + alone", function()
            assert.are.equal("a b/c\0d+e", Transfer.urlDecode("a%20b%2Fc%00d+e"))
            assert.are.equal("100%", Transfer.urlDecode("100%"))
            local query = Transfer.parseQuery("name=first&name=second&x=%E4%B8%89")
            assert.are.equal("first", query.name)
            assert.are.equal("三", query.x)
        end)

        it("accepts HTTP/1.0 and a head without the blank line", function()
            local req = assert(Transfer.parseHead("GET / HTTP/1.0\r\nHost: x"))
            assert.are.equal("1.0", req.version)
            assert.is_nil(req.content_length)
        end)

        it("answers 400 to malformed heads", function()
            local bad = {
                "", "GET", "GET /", "GET / HTTP/2.0", "get / HTTP/1.1", "GET  / HTTP/1.1",
                "GET http://example.com/ HTTP/1.1", "GET * HTTP/1.1",
                "GET / HTTP/1.1\r\nNoColon",
                "GET / HTTP/1.1\r\n: empty-name",
                "GET / HTTP/1.1\r\nBad Name: x",
                "GET / HTTP/1.1\r\nX: a\nInjected: b",
                "GET / HTTP/1.1\r\n folded: x",
                "PUT /upload HTTP/1.1\r\nContent-Length: -1",
                "PUT /upload HTTP/1.1\r\nContent-Length: 12abc",
                "PUT /upload HTTP/1.1\r\nContent-Length: 1e9",
                "PUT /upload HTTP/1.1\r\nContent-Length: 9999999999999999999999",
                "PUT /upload HTTP/1.1\r\nContent-Length: 5\r\nContent-Length: 6",
                "PUT /upload HTTP/1.1\r\nContent-Length: 5\r\nTransfer-Encoding: chunked",
            }
            for _, head in ipairs(bad) do
                local req, status = Transfer.parseHead(head)
                assert.is_nil(req, head)
                assert.are.equal(400, status)
            end
            assert.is_nil(Transfer.parseHead(nil))
        end)

        it("allows a repeated but identical Content-Length", function()
            local req = assert(Transfer.parseHead("PUT /upload HTTP/1.1\r\nContent-Length: 5\r\nContent-Length: 5"))
            assert.are.equal(5, req.content_length)
        end)
    end)

    describe("connection", function()
        it("serves the page with strict headers and no secrets in it", function()
            local session = newSession()
            local res = talk(session, "GET / HTTP/1.1\r\nHost: x\r\n\r\n")
            assert.are.equal(1, #res)
            assert.are.equal(200, res[1].status)
            assert.are.equal("text/html; charset=utf-8", res[1].headers["content-type"])
            assert.are.equal("nosniff", res[1].headers["x-content-type-options"])
            assert.are.equal("DENY", res[1].headers["x-frame-options"])
            assert.are.equal("no-store", res[1].headers["cache-control"])
            local csp = res[1].headers["content-security-policy"]
            assert.truthy(csp:find("default-src 'none'", 1, true))
            assert.truthy(csp:find("script-src 'nonce-" .. session.nonce .. "'", 1, true))
            assert.truthy(csp:find("frame-ancestors 'none'", 1, true))
            assert.is_nil(csp:find("unsafe", 1, true))
            local body = res[1].body
            assert.are.equal(tonumber(res[1].headers["content-length"]), #body)
            assert.truthy(body:find("Send books to this Kindle", 1, true))
            assert.truthy(body:find('<script nonce="' .. session.nonce .. '">', 1, true))
            assert.is_nil(body:find(TOKEN, 1, true))
            -- Self-contained: nothing is loaded from anywhere else.
            assert.is_nil(body:find("https?://"))
            assert.is_nil(body:find("src=", 1, true))
            assert.is_nil(body:find("innerHTML", 1, true))
        end)

        it("answers HEAD without a body", function()
            local conn = newSession():newConnection()
            conn:feed("HEAD / HTTP/1.1\r\nHost: x\r\n\r\n")
            local raw = conn:takeOutput()
            assert.truthy(raw:find("^HTTP/1%.1 200 "))
            assert.truthy(raw:find("\r\n\r\n$"))
            assert.truthy(tonumber(raw:match("Content%-Length: (%d+)")) > 1000)
        end)

        it("saves an upload and reports it", function()
            local session = newSession()
            local body = string.rep("book bytes ", 1000)
            local res, conn = talk(session, upload("My%20Book.epub", body))
            assert.are.equal(201, res[1].status)
            assert.are.equal("application/json; charset=utf-8", res[1].headers["content-type"])
            assert.are.equal('{"name":"My Book.epub","ok":true}', res[1].body)
            assert.are.equal("head", conn.state)
            assert.are.same({ "My Book.epub" }, listDir(session.dir))
            assert.are.equal(body, readFile(session.dir .. "/My Book.epub"))
            local events = session.events
            assert.are.equal("start", events[1].kind)
            assert.are.equal("done", events[#events].kind)
            assert.are.equal(session.dir .. "/My Book.epub", events[#events].info.path)
            assert.are.equal(#body, events[#events].info.size)
            assert.are.equal(0, session.pending_bytes)
        end)

        it("gives the same result wherever the bytes are split", function()
            local body = "0123456789\r\n\r\nGET / HTTP/1.1\r\n\r\n" .. string.rep("\0\255\r\n", 20)
            local request = upload("split.epub", body)
            -- Every two-piece split.
            for cut = 1, #request - 1 do
                local session = newSession()
                local conn = session:newConnection()
                conn:feed(request:sub(1, cut))
                conn:feed(request:sub(cut + 1))
                local res = parseResponses(conn:takeOutput())
                assert.are.equal(1, #res, "cut at " .. cut)
                assert.are.equal(201, res[1].status, "cut at " .. cut)
                assert.are.equal(body, readFile(session.dir .. "/split.epub"))
                assert.are.same({ "split.epub" }, listDir(session.dir))
            end
            -- And in pieces of 1, 2, 3, 7 and 64 bytes.
            for _, piece in ipairs({ 1, 2, 3, 7, 64 }) do
                local session = newSession()
                local res = talk(session, request, piece)
                assert.are.equal(201, res[1].status)
                assert.are.equal(body, readFile(session.dir .. "/split.epub"))
            end
        end)

        it("handles several requests on one connection, even pipelined", function()
            local session = newSession()
            local stream = upload("one.epub", "first") .. "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
                .. upload("two.pdf", "second") .. upload("one.epub", "again")
            for _, piece in ipairs({ #stream, 5 }) do
                local res = talk(session, stream, piece)
                assert.are.equal(4, #res)
                assert.are.equal(201, res[1].status)
                assert.are.equal(200, res[2].status)
                assert.are.equal(201, res[3].status)
                assert.are.equal(201, res[4].status)
            end
            assert.are.same({ "one (2).epub", "one (3).epub", "one (4).epub", "one.epub", "two (2).pdf", "two.pdf" },
                listDir(session.dir))
            assert.are.equal("first", readFile(session.dir .. "/one.epub"))
            assert.are.equal("again", readFile(session.dir .. "/one (2).epub"))
        end)

        it("never overwrites: a second book with the same name is numbered", function()
            local session = newSession()
            writeFile(session.dir .. "/Same.epub", "original")
            local res = talk(session, upload("Same.epub", "new one"))
            assert.are.equal(201, res[1].status)
            assert.are.equal('{"name":"Same (2).epub","ok":true}', res[1].body)
            assert.are.equal("original", readFile(session.dir .. "/Same.epub"))
            assert.are.equal("new one", readFile(session.dir .. "/Same (2).epub"))
        end)

        it("doesn't overwrite a file that appears while the upload is running", function()
            local session = newSession()
            local request = upload("Race.epub", "uploaded")
            local conn = session:newConnection()
            conn:feed(request:sub(1, #request - 3))
            writeFile(session.dir .. "/Race.epub", "someone else")
            conn:feed(request:sub(-3))
            local res = parseResponses(conn:takeOutput())
            assert.are.equal(201, res[1].status)
            assert.are.equal("someone else", readFile(session.dir .. "/Race.epub"))
            assert.are.equal("uploaded", readFile(session.dir .. "/Race (2).epub"))
        end)

        it("answers 403 without the right token and saves nothing", function()
            local session = newSession()
            local attempts = {
                upload("a.epub", "data", { token = false }),
                upload("a.epub", "data", { token = "" }),
                upload("a.epub", "data", { token = "0123456789ABCDEE" }),
                upload("a.epub", "data", { token = "0123456789ABCDEF0" }),
                upload("a.epub", "data", { token = false, query = "&t=WRONGWRONGWRONG1" }),
                upload("a.epub", "data", { token = false, method = "POST" }),
                "GET /api/hello HTTP/1.1\r\nHost: x\r\n\r\n",
                "GET /api/hello?t=nope HTTP/1.1\r\nHost: x\r\n\r\n",
            }
            for i, request in ipairs(attempts) do
                local res, conn = talk(session, request)
                assert.are.equal(403, res[1].status, "attempt " .. i)
                assert.are.equal("close", res[1].headers.connection)
                assert.truthy(res[1].body:find('"ok":false', 1, true))
                assert.are_not.equal("head", conn.state)
            end
            assert.are.same({}, listDir(session.dir))
            assert.are.same({}, session.events)
        end)

        it("accepts the token in the header or the query, typed any way", function()
            local session = newSession()
            assert.are.equal(201, talk(session, upload("h.epub", "x"))[1].status)
            assert.are.equal(201, talk(session, upload("q.epub", "x", { token = false, query = "&t=" .. TOKEN }))[1].status)
            assert.are.equal(201, talk(session, upload("d.epub", "x", { token = "0123-4567-89ab-cdef" }))[1].status)
            local res = talk(session, "GET /api/hello HTTP/1.1\r\nHost: x\r\nX-Khome-Token: " .. TOKEN .. "\r\n\r\n")
            assert.are.equal(200, res[1].status)
            assert.truthy(res[1].body:find('"ok":true', 1, true))
            assert.truthy(res[1].body:find('"max":' .. Transfer.MAX_SIZE, 1, true))
            assert.truthy(res[1].body:find('"epub"', 1, true))
            assert.is_nil(res[1].body:find(TOKEN, 1, true))
        end)

        it("refuses requests sent by another web site", function()
            local session = newSession()
            local res = talk(session, upload("x.epub", "data", { headers = { "Origin: http://evil.example" } }))
            assert.are.equal(403, res[1].status)
            res = talk(session, upload("x.epub", "data", { headers = { "Origin: null" } }))
            assert.are.equal(403, res[1].status)
            assert.are.same({}, listDir(session.dir))
            res = talk(session, upload("x.epub", "data", { headers = { "Origin: http://192.168.1.23:8080" } }))
            assert.are.equal(201, res[1].status)
        end)

        it("answers 404 for unknown paths, with or without the token", function()
            local session = newSession()
            local paths = { "/nope", "/upload/", "/upload/x.epub", "/..", "/../etc/passwd", "/favicon.ico",
                "/api", "/api/files", "/download", "/Dune.epub", "//", "/%2e%2e/" }
            for _, path in ipairs(paths) do
                local res = talk(session, "GET " .. path .. " HTTP/1.1\r\nHost: x\r\nX-Khome-Token: " .. TOKEN .. "\r\n\r\n")
                assert.are.equal(404, res[1].status, path)
                res = talk(session, "GET " .. path .. " HTTP/1.1\r\nHost: x\r\n\r\n")
                assert.are.equal(404, res[1].status, path)
            end
        end)

        it("answers 405 for the wrong method", function()
            local session = newSession()
            local cases = {
                { "GET /upload?name=a.epub HTTP/1.1", "PUT, POST" },
                { "DELETE /upload?name=a.epub HTTP/1.1", "PUT, POST" },
                { "OPTIONS /upload HTTP/1.1", "PUT, POST" },
                { "POST / HTTP/1.1", "GET, HEAD" },
                { "DELETE / HTTP/1.1", "GET, HEAD" },
                { "POST /api/hello HTTP/1.1", "GET" },
            }
            for _, case in ipairs(cases) do
                local res = talk(session, case[1] .. "\r\nHost: x\r\nX-Khome-Token: " .. TOKEN .. "\r\n\r\n")
                assert.are.equal(405, res[1].status, case[1])
                assert.are.equal(case[2], res[1].headers.allow)
                -- No CORS permission is ever given.
                assert.is_nil(res[1].headers["access-control-allow-origin"])
            end
        end)

        it("answers 400 to a malformed request and 431 to an endless head", function()
            local session = newSession()
            assert.are.equal(400, talk(session, "NONSENSE\r\n\r\n")[1].status)
            local res, conn = talk(session, "GET / HTTP/1.1\r\nX-Filler: " .. string.rep("a", Transfer.MAX_HEAD + 10))
            assert.are.equal(431, res[1].status)
            assert.are.equal("closed", conn.state)
            res = talk(session, "GET / HTTP/1.1\r\nX-Filler: " .. string.rep("a", Transfer.MAX_HEAD + 10) .. "\r\n\r\n")
            assert.are.equal(431, res[1].status)
        end)

        it("refuses bad names with 400 and stays inside the folder", function()
            local session = newSession()
            local names = { "..%2F..%2Fetc%2Fevil.epub", "..%5Cevil.epub", "%2E%2E%2Fevil.epub", ".hidden.epub",
                "x.sh", "evil%00.epub", "evil.epub%00.sh", "a%0Ab.epub", "", "%2F", "x.epub%2F..", }
            for _, name in ipairs(names) do
                local res = talk(session, upload(name, "data"))
                assert.are.equal(400, res[1].status, name)
            end
            assert.are.equal(400, talk(session, "PUT /upload HTTP/1.1\r\nX-Khome-Token: " .. TOKEN .. "\r\nContent-Length: 1\r\n\r\nx")[1].status)
            assert.are.same({}, listDir(session.dir))
            -- Nothing landed next to the folder either.
            for _, entry in ipairs(listDir(tmp_root)) do
                assert.truthy(entry:find("^d%d+$"), entry)
            end

            -- A folder in the name is dropped, not followed.
            local outer = newDir()
            assert(lfs.mkdir(outer .. "/inner"))
            session = newSession{ dir = outer .. "/inner" }
            local res = talk(session, upload("sub%2Fdeep%2Fbook.epub", "data"))
            assert.are.equal(201, res[1].status)
            assert.are.same({ "book.epub" }, listDir(outer .. "/inner"))
            assert.are.same({ "inner" }, listDir(outer))
        end)

        it("takes the name from a header when the query has none", function()
            local session = newSession()
            local res = talk(session, "PUT /upload HTTP/1.1\r\nX-Khome-Token: " .. TOKEN
                .. "\r\nX-Khome-Name: From%20Header.pdf\r\nContent-Length: 3\r\n\r\npdf")
            assert.are.equal(201, res[1].status)
            assert.are.same({ "From Header.pdf" }, listDir(session.dir))
        end)

        it("refuses an oversized upload before reading it", function()
            local session = newSession{ max_size = 1000 }
            local request = upload("big.pdf", "", { length = 1001 })
            local res, conn = talk(session, request)
            assert.are.equal(413, res[1].status)
            assert.truthy(res[1].body:find("too big", 1, true))
            assert.are.equal("close", res[1].headers.connection)
            -- The body that is still coming is swallowed, not saved and not parsed as a request.
            assert.are.equal("discard", conn.state)
            conn:feed(string.rep("x", 500) .. "GET / HTTP/1.1\r\n\r\n")
            assert.are.equal("", conn:takeOutput())
            conn:feed(string.rep("x", 600))
            assert.are.equal("closed", conn.state)
            assert.are.equal("", conn:takeOutput())
            assert.are.same({}, listDir(session.dir))
            -- Exactly at the limit is fine.
            assert.are.equal(201, talk(session, upload("ok.pdf", string.rep("x", 1000)))[1].status)
        end)

        it("checks the default limit is 500 MB", function()
            assert.are.equal(500 * 1024 * 1024, Transfer.MAX_SIZE)
            local session = newSession{ free_space = function() return 2 ^ 40 end }
            local res = talk(session, upload("huge.pdf", "", { length = Transfer.MAX_SIZE + 1 }))
            assert.are.equal(413, res[1].status)
        end)

        it("refuses when the drive is too full, counting uploads in progress", function()
            local free = 100 * 1024 * 1024
            local session = newSession{ free_space = function() return free end }
            local res = talk(session, upload("a.pdf", "", { length = 90 * 1024 * 1024 }))
            assert.are.equal(507, res[1].status)
            assert.truthy(res[1].body:find("free space", 1, true))
            assert.are.same({}, listDir(session.dir))

            -- 60 MB is fine on its own, but not twice at the same time.
            local first = session:newConnection()
            first:feed(upload("b.pdf", "", { length = 60 * 1024 * 1024 }))
            assert.are.equal("body", first.state)
            res = talk(session, upload("c.pdf", "", { length = 60 * 1024 * 1024 }))
            assert.are.equal(507, res[1].status)
            first:abort("test")
            assert.are.equal(0, session.pending_bytes)
            assert.are.same({}, listDir(session.dir))
        end)

        it("needs a length and refuses chunked or empty bodies", function()
            local session = newSession()
            local res = talk(session, upload("a.epub", "", { length = false }))
            assert.are.equal(411, res[1].status)
            res = talk(session, upload("a.epub", "", { length = false, headers = { "Transfer-Encoding: chunked" } }))
            assert.are.equal(411, res[1].status)
            res = talk(session, upload("a.epub", "", { length = 0 }))
            assert.are.equal(400, res[1].status)
            assert.are.same({}, listDir(session.dir))
        end)

        it("sends 100 Continue only for an upload it accepts", function()
            local session = newSession{ max_size = 100 }
            local conn = session:newConnection()
            conn:feed(upload("a.epub", "", { length = 5, headers = { "Expect: 100-continue" } }))
            assert.are.equal("HTTP/1.1 100 Continue\r\n\r\n", conn:takeOutput())
            conn:feed("12345")
            assert.are.equal(201, parseResponses(conn:takeOutput())[1].status)

            conn = session:newConnection()
            conn:feed(upload("b.epub", "", { length = 500, headers = { "Expect: 100-continue" } }))
            local res = parseResponses(conn:takeOutput())
            assert.are.equal(413, res[1].status)
            assert.are.equal("closed", conn.state)
        end)

        it("removes the partial file when the sender disappears", function()
            local session = newSession()
            local conn = session:newConnection()
            conn:feed(upload("gone.epub", "half", { length = 1000 }))
            assert.are.equal("body", conn.state)
            assert.are.same({ "gone.epub" .. Transfer.PART_SUFFIX }, listDir(session.dir))
            conn:abort("disconnected")
            assert.are.same({}, listDir(session.dir))
            assert.are.equal("closed", conn.state)
            assert.are.equal("failed", session.events[#session.events].kind)
            assert.are.equal("gone.epub", session.events[#session.events].info.name)
            assert.are.equal(0, session.pending_bytes)
            -- Nothing more is accepted on it.
            conn:feed(string.rep("x", 996))
            assert.are.equal("", conn:takeOutput())
            assert.are.same({}, listDir(session.dir))
        end)

        it("answers 500 and cleans up when the folder vanishes", function()
            local session = newSession()
            local dir = session.dir
            session.dir = dir .. "/missing"
            local res = talk(session, upload("a.epub", "data"))
            assert.are.equal(500, res[1].status)
            assert.are.same({}, listDir(dir))
        end)

        it("keeps a failing event handler from breaking the transfer", function()
            local session = newSession()
            session.on_event = function() error("boom") end
            local res = talk(session, upload("a.epub", "data"))
            assert.are.equal(201, res[1].status)
            assert.are.equal("data", readFile(session.dir .. "/a.epub"))
        end)

        it("clears leftovers of an interrupted transfer, and only those", function()
            local dir = newDir()
            writeFile(dir .. "/Old.epub" .. Transfer.PART_SUFFIX, "x")
            writeFile(dir .. "/Keep.epub", "x")
            writeFile(dir .. "/download.part", "x")
            assert.are.equal(1, Transfer.removeStaleParts(dir))
            assert.are.same({ "Keep.epub", "download.part" }, listDir(dir))
            assert.are.equal(0, Transfer.removeStaleParts(dir .. "/missing"))
        end)
    end)

    describe("page", function()
        it("escapes text for HTML and for script", function()
            assert.are.equal("&lt;b&gt; &amp; &quot;x&quot; &#39;y&#39;", Page.escape("<b> & \"x\" 'y'"))
            assert.are.equal('"\\u003c/script\\u003e\\u0026 \\"q\\" \\\\ \\n\\u2028"',
                Page.json('</script>& "q" \\ \n\226\128\168'))
            assert.are.equal('{"a":[1,"x",true],"b":[]}', Page.json{ a = { 1, "x", true }, b = {} })
            assert.are.equal("524288000", Page.json(500 * 1024 * 1024))
        end)

        it("offers the accepted book types to the file picker", function()
            local html = Page.render{ nonce = "abc123", ext = { "epub", "fb2.zip", "bad\"type" } }
            assert.truthy(html:find('accept=".epub,.fb2.zip"', 1, true))
            assert.truthy(html:find('var EXT = ["epub","fb2.zip"];', 1, true))
            assert.truthy(html:find("multiple", 1, true))
            assert.is_nil(html:find("{{", 1, true))
        end)

        it("refuses a nonce that could break out of the markup", function()
            assert.has_error(function() Page.render{ nonce = '"><script>' } end)
            assert.has_error(function() Page.render{ nonce = "" } end)
        end)
    end)

    describe("network helpers", function()
        it("picks a usable address out of ip and ifconfig output", function()
            assert.are.equal("192.168.1.23", Transfer.parseInterfaceAddress(
                "3: wlan0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500\n    inet 192.168.1.23/24 brd 192.168.1.255 scope global wlan0\n"))
            assert.are.equal("10.0.0.7", Transfer.parseInterfaceAddress(
                "wlan0     Link encap:Ethernet  HWaddr 00:11:22:33:44:55\n          inet addr:10.0.0.7  Bcast:10.0.0.255  Mask:255.255.255.0\n"))
            assert.are.equal("192.168.0.5", Transfer.parseInterfaceAddress(
                "1: lo    inet 127.0.0.1/8 scope host lo\n2: wlan0    inet 192.168.0.5/24 scope global wlan0\n"))
            assert.is_nil(Transfer.parseInterfaceAddress("wlan0: no address here"))
            assert.is_nil(Transfer.parseInterfaceAddress(nil))
        end)

        it("rejects addresses nobody else can reach", function()
            assert.is_nil(Transfer.usableIPv4("127.0.0.1"))
            assert.is_nil(Transfer.usableIPv4("0.0.0.0"))
            assert.is_nil(Transfer.usableIPv4("999.1.1.1"))
            assert.is_nil(Transfer.usableIPv4("1.2.3.4; rm -rf /"))
            assert.is_nil(Transfer.usableIPv4(nil))
            assert.are.equal("192.168.1.23", Transfer.usableIPv4("192.168.1.23"))
        end)
    end)

    describe("screen and service", function()
        local TransferScreen, UIManager

        setup(function()
            TransferScreen = require("khome_transfer_screen")
            UIManager = require("ui/uimanager")
        end)

        local function fakeNet(online)
            return {
                isOnline = function() return online end,
                localIP = function() return online and "192.168.1.23" or nil end,
                turnOn = function(callback) online = true; callback() end,
            }
        end

        it("serves only while the screen is open, and tells the library about new books", function()
            local dir = newDir()
            writeFile(dir .. "/Leftover.epub" .. Transfer.PART_SUFFIX, "from a crash")
            local standby_before = UIManager._prevent_standby_count
            local seen = {}
            local real_broadcast = UIManager.broadcastEvent
            UIManager.broadcastEvent = function(this, event)
                seen[#seen + 1] = event
                return real_broadcast(this, event)
            end
            finally(function() UIManager.broadcastEvent = real_broadcast end)

            local screen = TransferScreen:new{ dir = dir, port = 0, net = fakeNet(true) }
            UIManager:show(screen)
            local service = assert(screen.service)
            assert.are.same({}, listDir(dir))
            assert.truthy(service.address:find("^http://192%.168%.1%.23:%d+$"))
            local token = service.session.token
            assert.are.equal(service.address .. "/#" .. token, service.url)
            assert.are.equal(Transfer.formatCode(token), service.code)
            assert.are.equal(standby_before + 1, UIManager._prevent_standby_count)
            local view = screen:currentView()
            assert.are.equal("ready", view.mode)
            assert.are.equal(service.url, view.url)
            assert.are.same({}, view.lines)

            -- A book arrives over a real socket.
            local client = assert(socket.tcp())
            client:settimeout(2)
            assert(client:connect("127.0.0.1", service.port))
            local body = string.rep("page ", 5000)
            assert(client:send(table.concat({
                "PUT /upload?name=Arrived.epub HTTP/1.1", "Host: x", "X-Khome-Token: " .. token,
                "Content-Length: " .. #body, "Connection: close", "", body,
            }, "\r\n")))
            local answer
            for _ = 1, 200 do
                service:poll()
                client:settimeout(0.01)
                local data, _, partial = client:receive("*a")
                answer = data or partial
                if answer and answer ~= "" then break end
            end
            client:close()
            assert.truthy(answer:find("^HTTP/1%.1 201 "))
            assert.are.equal(body, readFile(dir .. "/Arrived.epub"))

            local changed
            for _, event in ipairs(seen) do
                if event.handler == "onKhomeLibraryChanged" then changed = event.args[1] end
            end
            assert.are.equal(dir .. "/Arrived.epub", changed)
            view = screen:currentView()
            assert.are.same({ "Received: Arrived.epub" }, view.lines)
            assert.are.equal("1 book received", view.summary)

            -- Closing the screen stops everything.
            local port = service.port
            UIManager:close(screen)
            assert.is_true(screen.closed)
            assert.is_nil(screen.service)
            assert.is_falsy(service.running)
            assert.is_false(service.server:isRunning())
            assert.is_nil(service.url)
            assert.are.equal(standby_before, UIManager._prevent_standby_count)
            local probe = socket.tcp()
            probe:settimeout(1)
            assert.is_nil(probe:connect("127.0.0.1", port))
            probe:close()
        end)

        it("asks for Wi-Fi when it is off, and starts once it is on", function()
            local screen = TransferScreen:new{ dir = newDir(), port = 0, net = fakeNet(false) }
            assert.is_nil(screen.service)
            local view = screen:currentView()
            assert.are.equal("message", view.mode)
            assert.truthy(view.text:find("Wi-Fi is off", 1, true))
            assert.are.equal("Turn on Wi-Fi", view.button_text)
            view.button_callback()
            assert.is_table(screen.service)
            assert.are.equal("ready", screen:currentView().mode)
            -- Losing Wi-Fi stops the server; getting it back starts a new session with a new code.
            local first_code = screen.service.code
            screen:onNetworkDisconnected()
            assert.is_nil(screen.service)
            assert.are.equal("message", screen:currentView().mode)
            screen:onNetworkConnected()
            assert.is_table(screen.service)
            assert.are_not.equal(first_code, screen.service.code)
            screen:onCloseWidget()
            assert.is_nil(screen.service)
        end)

        it("says so when it can't start", function()
            local screen = TransferScreen:new{ dir = tmp_root .. "/no-such-folder", port = 0, net = fakeNet(true) }
            assert.is_nil(screen.service)
            local view = screen:currentView()
            assert.are.equal("message", view.mode)
            assert.is_nil(view.button_text)
            screen:onCloseWidget()
        end)

        it("closes itself when the device goes to sleep or nobody comes", function()
            local screen = TransferScreen:new{ dir = newDir(), port = 0, net = fakeNet(true) }
            UIManager:show(screen)
            local service = screen.service
            screen:onSuspend()
            assert.is_true(screen.closed)
            assert.is_falsy(service.running)

            screen = TransferScreen:new{ dir = newDir(), port = 0, net = fakeNet(true) }
            UIManager:show(screen)
            service = screen.service
            service.server.last_activity = socket.gettime() - Transfer.IDLE_CLOSE_S - 1
            service:poll()
            assert.is_true(screen.closed)
            assert.is_falsy(service.running)
            -- (the "closed because idle" notice is left on the stack; clear it)
            for i = #UIManager._window_stack, 1, -1 do UIManager:close(UIManager._window_stack[i].widget) end
        end)
    end)

    describe("server over loopback", function()
        local server, session

        local function start(opts)
            session = newSession(opts)
            server = Transfer.Server:new{ session = session, host = "127.0.0.1", port = 0 }
            assert(server:start())
            assert.is_true(server.port > 0)
        end

        local function connect()
            local client = assert(socket.tcp())
            client:settimeout(2)
            assert(client:connect("127.0.0.1", server.port))
            client:settimeout(0)
            return client
        end

        -- Push `request` through `client` in small steps while pumping the server by hand,
        -- and collect what comes back until one complete response has arrived.
        local function exchange(client, request, step, no_answer)
            step = step or 16384
            local sent, chunks = 0, {}
            local deadline = socket.gettime() + 20
            local longest_poll = 0
            while socket.gettime() < deadline do
                if sent < #request then
                    local last, _, partial = client:send(request, sent + 1, math.min(#request, sent + step))
                    sent = last or partial or sent
                end
                local before = socket.gettime()
                server:poll(0.01)
                longest_poll = math.max(longest_poll, socket.gettime() - before)
                local data, err, partial = client:receive(65536)
                data = data or partial
                if data and #data > 0 then chunks[#chunks + 1] = data end
                local res = parseResponses(table.concat(chunks):gsub("^HTTP/1%.1 100 Continue\r\n\r\n", ""))
                if res[1] and #res[1].body == (tonumber(res[1].headers["content-length"]) or 0) then
                    return res[1], longest_poll
                end
                if err == "closed" then break end
                if no_answer and sent == #request then
                    for _ = 1, 10 do server:poll(0.01) end
                    break
                end
            end
            return nil, longest_poll
        end

        after_each(function()
            if server then server:stop() end
            server = nil
        end)

        it("receives a real file intact", function()
            start()
            local f = assert(io.open("/dev/urandom", "rb"))
            local body = f:read(3 * 1024 * 1024 + 12345)
            f:close()
            local client = connect()
            local res, longest_poll = exchange(client, upload("Loopback%20%E4%B8%89.epub", body), 50000)
            assert.is_table(res)
            assert.are.equal(201, res.status)
            assert.are.equal('{"name":"Loopback 三.epub","ok":true}', res.body)
            local saved = readFile(session.dir .. "/Loopback 三.epub")
            assert.are.equal(#body, #saved)
            assert.are.equal(sha2.md5(body), sha2.md5(saved))
            assert.are.equal(sha2.sha256(body), sha2.sha256(saved))
            assert.are.same({ "Loopback 三.epub" }, listDir(session.dir))
            -- One poll never holds the loop for long (budget 10 ms here; allow for a slow test machine).
            assert.is_true(longest_poll < 0.25, "a poll took " .. longest_poll .. " s")
            -- The same connection serves the next book.
            res = exchange(client, upload("second.pdf", "small"))
            assert.are.equal(201, res.status)
            assert.are.equal("small", readFile(session.dir .. "/second.pdf"))
            client:close()
            server:poll(0.01)
            assert.are.equal(0, server:connectionCount())
        end)

        it("serves the page and refuses a missing token over the wire", function()
            start()
            local client = connect()
            local res = exchange(client, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            assert.are.equal(200, res.status)
            assert.truthy(res.body:find("</html>", 1, true))
            res = exchange(client, upload("a.epub", "data", { token = false }))
            assert.are.equal(403, res.status)
            client:close()
            assert.are.same({}, listDir(session.dir))
        end)

        it("deletes the partial file when the sender hangs up", function()
            start()
            local client = connect()
            local request = upload("Dropped.epub", string.rep("x", 100000), { length = 5000000 })
            local res = exchange(client, request, nil, true)
            assert.is_nil(res)
            assert.are.same({ "Dropped.epub" .. Transfer.PART_SUFFIX }, listDir(session.dir))
            client:close()
            for _ = 1, 20 do server:poll(0.01) end
            assert.are.same({}, listDir(session.dir))
            assert.are.equal(0, server:connectionCount())
            assert.are.equal("failed", session.events[#session.events].kind)
        end)

        it("deletes partial files and stops listening on stop()", function()
            start()
            local client = connect()
            exchange(client, upload("Stopped.epub", string.rep("x", 1000), { length = 5000000 }), nil, true)
            assert.are.same({ "Stopped.epub" .. Transfer.PART_SUFFIX }, listDir(session.dir))
            local port = server.port
            server:stop()
            assert.is_false(server:isRunning())
            assert.are.same({}, listDir(session.dir))
            client:close()
            local probe = socket.tcp()
            probe:settimeout(1)
            assert.is_nil(probe:connect("127.0.0.1", port))
            probe:close()
            assert.is_false(server:poll(0.01))
        end)

        it("drops a visitor that never finishes its request", function()
            start()
            local client = connect()
            client:send("GET / HTTP/1.1\r\nHost: slow")
            server:poll(0.01)
            assert.are.equal(1, server:connectionCount())
            server.conns[1].last = socket.gettime() - 3600
            server:poll(0.01)
            assert.are.equal(0, server:connectionCount())
            client:close()
        end)

        it("limits how many visitors it serves at once", function()
            start()
            local clients = {}
            for i = 1, Transfer.MAX_CONNECTIONS + 4 do clients[i] = connect() end
            for _ = 1, 5 do server:poll(0.01) end
            assert.are.equal(Transfer.MAX_CONNECTIONS, server:connectionCount())
            for _, client in ipairs(clients) do client:close() end
        end)

        it("moves to the next port when the first is taken", function()
            start()
            local taken = server.port
            local second = Transfer.Server:new{ session = session, host = "127.0.0.1", port = taken, port_tries = 5 }
            assert(second:start())
            assert.is_true(second.port > taken and second.port < taken + 5)
            local third = Transfer.Server:new{ session = session, host = "127.0.0.1", port = taken, port_tries = 1 }
            local ok, err = third:start()
            assert.is_nil(ok)
            assert.is_string(err)
            second:stop()
        end)
    end)
end)
