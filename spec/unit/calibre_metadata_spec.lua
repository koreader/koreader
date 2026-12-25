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
end)
