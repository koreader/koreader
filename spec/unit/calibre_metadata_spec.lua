describe("CalibreMetadata prune", function()
    local CalibreMetadata
    local util
    local rapidjson
    local original_package_path
    local original_loaded = {}
    local tmp_root
    local counter = 0

    local function touch(path, content)
        util.makePath(path:match("^(.*)/[^/]*$"))
        local f = assert(io.open(path, "wb"))
        f:write(content or "x")
        f:close()
    end

    local function newLibrary()
        counter = counter + 1
        local dir = tmp_root .. "/lib" .. counter
        util.makePath(dir)
        return dir
    end

    local function makeEntry(lpath, n)
        return {
            uuid = string.format("00000000-0000-4000-8000-%012d", n),
            lpath = lpath,
            last_modified = "2001-02-03T04:05:06.000000+00:00",
            size = 12345 + n,
            title = "Title " .. n,
            authors = { "Author " .. n },
            author_sort = "Author, " .. n,
            tags = { "tag" .. n },
            series = rapidjson.null,
            series_index = rapidjson.null,
        }
    end

    -- Writes a metadata.calibre listing the given lpaths, in order, and creates
    -- the files of those that are not in missing (a set of lpaths).
    local function makeLibrary(lpaths, missing)
        local dir = newLibrary()
        local entries = {}
        for n, lpath in ipairs(lpaths) do
            entries[n] = makeEntry(lpath, n)
            if not missing[lpath] then
                touch(dir .. "/" .. lpath)
            end
        end
        rapidjson.dump(rapidjson.array(entries), dir .. "/metadata.calibre", { pretty = true })
        return dir
    end

    -- Runs init on dir, and checks that exactly the expected lpaths are left, in order,
    -- both in memory and in the saved file.
    local function checkInit(dir, expected)
        local pruned_before = CalibreMetadata.prune
        local pruned
        CalibreMetadata.prune = function(self)
            pruned = pruned_before(self)
            return pruned
        end
        local ok, err = pcall(CalibreMetadata.init, CalibreMetadata, dir)
        CalibreMetadata.prune = pruned_before
        assert(ok, err)
        local kept = {}
        for _, book in ipairs(CalibreMetadata.books) do
            table.insert(kept, book.lpath)
        end
        assert.are.same(expected, kept)
        local saved = {}
        for _, book in ipairs(assert(rapidjson.load_calibre(dir .. "/metadata.calibre"))) do
            table.insert(saved, book.lpath)
        end
        assert.are.same(expected, saved)
        return pruned
    end

    setup(function()
        require("commonrequire")
        util = require("util")
        rapidjson = require("rapidjson")
        original_package_path = package.path
        for _, name in ipairs({ "extensions", "metadata" }) do
            original_loaded[name] = package.loaded[name]
            package.loaded[name] = nil
        end
        package.path = "plugins/calibre.koplugin/?.lua;" .. original_package_path
        CalibreMetadata = dofile("plugins/calibre.koplugin/metadata.lua")
        tmp_root = os.tmpname()
        os.remove(tmp_root)
        util.makePath(tmp_root)
    end)

    teardown(function()
        package.path = original_package_path
        for name, mod in pairs(original_loaded) do
            package.loaded[name] = mod
        end
        if tmp_root then
            require("ffi/util").purgeDir(tmp_root)
        end
    end)

    before_each(function()
        CalibreMetadata:clean()
    end)

    it("prunes all consecutive missing books in a single init", function()
        local lpaths, missing, expected = { "keep1.epub" }, {}, { "keep1.epub" }
        for i = 1, 50 do
            local lpath = string.format("gone%02d.epub", i)
            table.insert(lpaths, lpath)
            missing[lpath] = true
        end
        for _, lpath in ipairs({ "keep2.epub", "keep3.epub" }) do
            table.insert(lpaths, lpath)
            table.insert(expected, lpath)
        end
        local dir = makeLibrary(lpaths, missing)
        assert.are.equal(50, checkInit(dir, expected))
    end)

    it("prunes isolated missing books and those at the start and the end", function()
        local lpaths = { "gone1.epub", "a.epub", "gone2.epub", "b.epub", "c.epub", "gone3.epub", "gone4.epub" }
        local missing = { ["gone1.epub"] = true, ["gone2.epub"] = true, ["gone3.epub"] = true, ["gone4.epub"] = true }
        local dir = makeLibrary(lpaths, missing)
        assert.are.equal(4, checkInit(dir, { "a.epub", "b.epub", "c.epub" }))
    end)
end)
