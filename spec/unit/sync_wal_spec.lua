describe("Statistics database synced to the cloud", function()
    it("should upload the merged books when another connection is open", function()
        require("commonrequire")
        package.path = "plugins/statistics.koplugin/?.lua;" .. package.path
        local SQ3 = require("lua-ljsqlite3/init")
        local Statistics = dofile("plugins/statistics.koplugin/main.lua")
        local db_path = require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
        local income_path = db_path .. ".temp"
        local upload_path = db_path .. ".upload"
        local count_books = "SELECT count(*) FROM book;"
        local other_conn

        local function removeDBs()
            for _, suffix in ipairs({"", "-wal", "-shm", ".sync", ".temp", ".upload"}) do
                os.remove(db_path .. suffix)
            end
        end
        finally(function()
            if other_conn then other_conn:close() end
            removeDBs()
        end)

        removeDBs()
        for path, title in pairs({[db_path] = "local", [income_path] = "remote"}) do
            local conn = SQ3.open(path)
            Statistics:createDB(conn)
            conn:exec(string.format("INSERT INTO book (title, authors, md5, last_open) VALUES ('%s', '', '', 1);", title))
            conn:close()
        end

        other_conn = SQ3.open(db_path)
        assert.are.equal(1, tonumber(other_conn:rowexec(count_books)))
        assert.is_true(Statistics.onSync(db_path, db_path .. ".sync", income_path))

        -- What Cloud:sync() does once onSync() is done: a plain copy of the main file.
        require("ffi/util").copyFile(db_path, upload_path)
        local conn = SQ3.open(upload_path)
        local count = tonumber(conn:rowexec(count_books))
        conn:close()
        assert.are.equal(2, count)
    end)
end)
