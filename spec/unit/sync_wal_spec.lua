describe("Databases synced to the cloud", function()
    local SQ3, orig_package_path

    -- What Cloud:sync() does with the database once onSync() is done: a plain copy of the main file.
    local function countUploaded(path, query)
        local upload_path = path .. ".upload"
        require("ffi/util").copyFile(path, upload_path)
        local conn = SQ3.open(upload_path)
        local count = tonumber(conn:rowexec(query))
        conn:close()
        os.remove(upload_path)
        return count
    end

    local function removeDBs(path)
        for _, suffix in ipairs({"", "-wal", "-shm", ".sync", ".temp"}) do
            os.remove(path .. suffix)
        end
    end

    setup(function()
        require("commonrequire")
        SQ3 = require("lua-ljsqlite3/init")
        orig_package_path = package.path
        package.path = "plugins/statistics.koplugin/?.lua;plugins/vocabbuilder.koplugin/?.lua;" .. package.path
    end)

    teardown(function()
        package.path = orig_package_path
        package.unload("db")
    end)

    describe("statistics", function()
        local Statistics, db_path, other_conn
        local count_books = "SELECT count(*) FROM book;"

        local function createDB(path, title)
            local conn = SQ3.open(path)
            Statistics:createDB(conn)
            conn:exec(string.format("INSERT INTO book (title, authors, md5, last_open) VALUES ('%s', '', '', 1);", title))
            conn:close()
        end

        setup(function()
            Statistics = dofile("plugins/statistics.koplugin/main.lua")
            db_path = require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
        end)

        before_each(function()
            removeDBs(db_path)
            createDB(db_path, "local")
            createDB(db_path .. ".temp", "remote")
            other_conn = SQ3.open(db_path)
        end)

        after_each(function()
            other_conn:close()
            removeDBs(db_path)
        end)

        it("should upload the merged books when another connection is open", function()
            assert.are.equal(1, tonumber(other_conn:rowexec(count_books)))
            assert.is_true(Statistics.onSync(db_path, db_path .. ".sync", db_path .. ".temp"))
            assert.are.equal(2, countUploaded(db_path, count_books))
        end)

        it("should not upload when another connection is reading", function()
            local stmt = other_conn:prepare("SELECT title FROM book;")
            stmt:step()
            assert.is_false(Statistics.onSync(db_path, db_path .. ".sync", db_path .. ".temp"))
            stmt:close()
        end)
    end)

    describe("vocabulary builder", function()
        it("should upload the merged words when another connection is open", function()
            local count_words = "SELECT count(*) FROM vocabulary WHERE word = 'remote';"
            local db_path = require("datastorage"):getSettingsDir() .. "/vocabulary_builder.sqlite3"
            removeDBs(db_path)
            package.unload("db")
            local VocabDB = require("db")
            require("ffi/util").copyFile(db_path, db_path .. ".temp")
            local income_conn = SQ3.open(db_path .. ".temp")
            income_conn:exec("INSERT INTO vocabulary (word, create_time, due_time) VALUES ('remote', 1, 1);")
            income_conn:close()

            local other_conn = SQ3.open(db_path)
            assert.are.equal(0, tonumber(other_conn:rowexec(count_words)))
            assert.is_true(VocabDB.onSync(db_path, db_path .. ".sync", db_path .. ".temp"))
            assert.are.equal(1, countUploaded(db_path, count_words))

            other_conn:close()
            removeDBs(db_path)
        end)
    end)
end)
