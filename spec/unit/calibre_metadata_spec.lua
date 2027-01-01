describe("CalibreMetadata", function()
    local CalibreMetadata, dir, package_path

    setup(function()
        require("commonrequire")
        require("apps/filemanager/filemanager").instance = {
            bookinfo = {
                getDocProps = function(_, file)
                    local props = {
                        ["b.pdf"] = { display_title = "b", authors = "" },
                        ["c.pdf"] = { display_title = "c", pages = 1 },
                        ["d.cbz"] = { display_title = "d", pages = 1 },
                    }
                    return props[file:match("[^/]*$")]
                        or { title = "T", display_title = "T", authors = "A\nB & C" }
                end,
            },
        }
        package_path = package.path
        package.path = "plugins/calibre.koplugin/?.lua;" .. package_path
        CalibreMetadata = dofile("plugins/calibre.koplugin/metadata.lua")
        dir = os.tmpname()
        os.remove(dir)
        require("util").makePath(dir)
        io.open(dir .. "/keep.epub", "w"):close()
    end)

    teardown(function()
        require("apps/filemanager/filemanager").instance = nil
        package.path = package_path
        require("ffi/util").purgeDir(dir)
    end)

    before_each(function()
        CalibreMetadata:clean()
    end)

    it("should default to the visible metadata file name", function()
        local library = dir .. "/library"
        require("util").makePath(library)
        CalibreMetadata:init(library)
        assert.are.equal(library .. "/metadata.calibre", CalibreMetadata.metadata)
    end)

    it("should add the books found in the library folder once", function()
        local library = dir .. "/scan"
        require("util").makePath(library .. "/sub")
        for _, name in ipairs({ "a.epub", "sub/b.pdf", "c.pdf", "d.cbz", ".hidden.epub", "notes.xyz" }) do
            io.open(library .. "/" .. name, "w"):close()
        end
        CalibreMetadata:init(library)
        local _, index = CalibreMetadata:getBookUuid("a.epub")
        assert.are.equal("T", CalibreMetadata.books[index].title)
        assert.are.same({ "A", "B", "C" }, CalibreMetadata.books[index].authors)
        _, index = CalibreMetadata:getBookUuid("sub/b.pdf")
        assert.are.same({ "Unknown" }, CalibreMetadata.books[index].authors)
        local new_books = { ["sub/b.pdf"] = true, ["d.cbz"] = true }
        assert.are.same(new_books, CalibreMetadata.new_books)
        CalibreMetadata:init(library)
        assert.are.equal(4, #CalibreMetadata.books)
        assert.are.same(new_books, CalibreMetadata.new_books)
    end)

    it("should prune all consecutive missing books", function()
        CalibreMetadata.path = dir
        CalibreMetadata.metadata = dir .. "/metadata.calibre"
        CalibreMetadata.books = {
            { lpath = "gone1.epub" },
            { lpath = "gone2.epub" },
            { lpath = "gone3.epub" },
            { lpath = "keep.epub" },
        }
        CalibreMetadata:prune()
        assert.are.equal(1, #CalibreMetadata.books)
    end)

    describe("metadata written by calibre", function()
        local rapidjson = require("rapidjson")
        local library, metadata

        local function readFile()
            local f = io.open(metadata)
            local json = f:read("*a")
            f:close()
            return json
        end

        local function writeFile(json)
            local f = io.open(metadata, "w")
            f:write(json)
            f:close()
        end

        local function read(lpath)
            for _, book in ipairs(rapidjson.load(metadata)) do
                if book.lpath == lpath then return book end
            end
        end

        before_each(function()
            library = dir .. "/written"
            metadata = library .. "/metadata.calibre"
            require("util").makePath(library)
            for _, name in ipairs({ "a.epub", "b.epub" }) do
                io.open(library .. "/" .. name, "w"):close()
            end
            -- calibre indents the whole file by 2
            writeFile([[
[
  {
    "lpath": "a.epub",
    "uuid": "1",
    "title": "The A",
    "title_sort": "A, The",
    "authors": [
      "Nikki St. Crowe"
    ],
    "author_sort": "St. Crowe, Nikki",
    "tags": [
      "x"
    ],
    "series": null,
    "series_index": null,
    "size": 1,
    "last_modified": "2026-01-01T00:00:00+00:00",
    "pubdate": "1999-03-02T00:00:00+00:00",
    "publisher": "P",
    "rating": 8,
    "comments": "long",
    "thumbnail": null,
    "user_metadata": {
      "#owned": {
        "datatype": "bool",
        "name": "Owned",
        "is_custom": true,
        "is_multiple": null,
        "is_multiple2": {},
        "display": {},
        "#value#": false,
        "#extra#": null,
        "colnum": 1
      },
      "#mood": {
        "datatype": "text",
        "name": "Mood",
        "is_custom": true,
        "is_multiple": null,
        "is_multiple2": {},
        "display": {},
        "#value#": null,
        "#extra#": null,
        "colnum": 2
      },
      "#sub": {
        "datatype": "series",
        "name": "Sub",
        "is_custom": true,
        "is_multiple": null,
        "is_multiple2": {},
        "display": {},
        "#value#": "S",
        "#extra#": 3.0,
        "colnum": 3
      },
      "#shelves": {
        "datatype": "text",
        "name": "Shelves",
        "is_custom": true,
        "is_multiple": "|",
        "is_multiple2": {
          "cache_to_list": "|",
          "ui_to_list": ",",
          "list_to_ui": ", "
        },
        "display": {
          "is_names": false
        },
        "#value#": [
          "one",
          "two"
        ],
        "#extra#": null,
        "colnum": 4
      }
    }
  },
  {
    "lpath": "b.epub",
    "uuid": "2",
    "title": "B",
    "authors": [
      "B"
    ],
    "tags": {}
  }
]
]])
        end)

        it("should be kept when connecting", function()
            CalibreMetadata:init(library)
            CalibreMetadata:clean()
            CalibreMetadata:init(library)
            local book = read("a.epub")
            assert.are.equal("A, The", book.title_sort)
            assert.are.equal("St. Crowe, Nikki", book.author_sort)
            assert.are.equal("1999-03-02T00:00:00+00:00", book.pubdate)
            assert.are.equal("P", book.publisher)
            assert.are.equal(8, book.rating)
            assert.is_nil(book.comments)
            local columns = book.user_metadata
            assert.is_nil(columns["#mood"])
            assert.is_false(columns["#owned"]["#value#"])
            assert.are.equal("S", columns["#sub"]["#value#"])
            assert.are.equal(3, columns["#sub"]["#extra#"])
            -- calibre uses these to build collections from a custom column
            assert.are.same({
                datatype = "text",
                name = "Shelves",
                is_custom = true,
                is_multiple = "|",
                is_multiple2 = { cache_to_list = "|", ui_to_list = ",", list_to_ui = ", " },
                display = { is_names = false },
                ["#value#"] = { "one", "two" },
                ["#extra#"] = rapidjson.null,
            }, columns["#shelves"])
        end)

        it("should stay readable by calibre", function()
            CalibreMetadata:init(library)
            local json = readFile()
            -- calibre skips a book whose user_metadata is null
            assert.is_nil(json:find('"user_metadata": null', 1, true))
            assert.is_nil(json:find('"tags": {', 1, true))
        end)

        it("should be kept for a book received from calibre", function()
            CalibreMetadata:init(library)
            CalibreMetadata:addBook({ lpath = "b.epub", uuid = "2", title = "B", authors = { "B" }, tags = {},
                user_metadata = { ["#mood"] = { datatype = "text", ["#value#"] = "cosy", name = "Mood" } } })
            CalibreMetadata:saveBookList()
            assert.are.equal("cosy", read("b.epub").user_metadata["#mood"]["#value#"])
            assert.are.equal("S", read("a.epub").user_metadata["#sub"]["#value#"])
        end)

        it("should be kept when a text looks like the end of a book", function()
            writeFile((readFile():gsub('"The A"', '"The A\\n  },\\n  {"')))
            CalibreMetadata:init(library)
            assert.are.equal(2, #CalibreMetadata.books)
            assert.are.equal("The A\n  },\n  {", read("a.epub").title)
            assert.are.equal("S", read("a.epub").user_metadata["#sub"]["#value#"])
        end)

        it("should still load from a file with another layout", function()
            writeFile(rapidjson.encode(rapidjson.load(metadata)))
            CalibreMetadata:init(library)
            assert.are.equal("The A", read("a.epub").title)
            assert.are.equal("B", read("b.epub").title)
        end)

        it("should not load part of a damaged file", function()
            local json = readFile()
            writeFile(json:sub(1, -20))
            CalibreMetadata.metadata = metadata
            assert.are.equal(0, #CalibreMetadata:loadBookList())
        end)

        it("should not be touched by a search", function()
            local before = readFile()
            CalibreMetadata:init(library, true)
            assert.are.equal(2, #CalibreMetadata.books)
            assert.is_nil(CalibreMetadata.books[1].user_metadata)
            assert.are.equal(before, readFile())
        end)
    end)
end)
