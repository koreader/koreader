describe("CalibreMetadata", function()
    local CalibreMetadata, dir

    setup(function()
        require("commonrequire")
        CalibreMetadata = dofile("plugins/calibre.koplugin/metadata.lua")
        dir = os.tmpname()
        os.remove(dir)
        require("util").makePath(dir)
        io.open(dir .. "/keep.epub", "w"):close()
    end)

    teardown(function()
        require("ffi/util").purgeDir(dir)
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
