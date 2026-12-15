describe("Exporter plugin module", function()
    local readerui
    local sample_clippings, sample_epub
    local DocumentRegistry, Screen
    setup(function()
        require("commonrequire")
        disable_plugins()
        load_plugin("exporter.koplugin")
        local ReaderUI = require("apps/reader/readerui")
        DocumentRegistry = require("document/documentregistry")
        Screen = require("device").screen
        sample_epub = "spec/front/unit/data/juliet.epub"
        readerui = ReaderUI:new {
                dimen = Screen:getSize(),
                document = DocumentRegistry:openDocument(sample_epub),
            }

        sample_clippings = {
            ["Title1"] = {
                [1] = {
                    [1] = {
                        ["page"] = 6,
                        ["time"] = 1578946897,
                        ["sort"] = "highlight",
                        ["text"] = "Some important stuff 1",
                        ["drawer"] = "lighten"
                    }
                },
                [2] = {
                    [1] = {
                        ["page"] = 13,
                        ["time"] = 1578946903,
                        ["sort"] = "highlight",
                        ["text"] = "Some important stuff 2",
                        ["drawer"] = "lighten"
                    }
                },
                ["file"] = "path/to/title1",
                ["exported"] = {
                    ["txt"] = true,
                    ["html"] = true,
                },
                ["title"] = "Title1"
            },
            ["Title2"] = {
                [1] = {
                    [1] = {
                        ["page"] = 233,
                        ["time"] = 1578946918,
                        ["sort"] = "highlight",
                        ["text"] = "Some important stuff 3",
                        ["drawer"] = "lighten"
                    }
                },
                [2] = {
                    [1] = {
                        ["page"] = 237,
                        ["time"] = 1578947501,
                        ["sort"] = "highlight",
                        ["text"] = "",
                        ["drawer"] = "lighten",
                        ["image"] = {
                            ["hash"] = "cb7b40a63afc89f0aa452f2b655877e6",
                            ["png"] = "Binary Encoding of image"
                        },
                    }
                },
                ["file"] = "path/to/title2",
                ["exported"] = {
            },
                ["title"] = "Title2"
            },
        }

    end)
    teardown(function()
        readerui:onClose()
    end)

    it("should write clippings to a timestamped txt file", function()
        readerui.exporter.targets["text"].filepath = readerui.exporter.targets["text"]:getTimeStamp()
        local exportable = { sample_clippings.Title1 }
        local file_path = readerui.exporter.targets["text"]:getFilePath()
        readerui.exporter.targets["text"]:export(exportable)
        local f = io.open(file_path, "r")
        assert.is.truthy(string.find(f:read("*all"), "Some important stuff 1"))
        f:close()
        os.remove(file_path)
    end)

    it("should send ASCII-only JSON to Joplin", function()
        local http = require("socket.http")
        local rapidjson = require("rapidjson")
        local sent
        stub(http, "request", function(request)
            local chunks = {}
            for chunk in request.source do
                table.insert(chunks, chunk)
            end
            sent = table.concat(chunks)
            request.sink("{}")
            return 1, 200, {}, "HTTP/1.1 200 OK"
        end)
        local body = { title = "Ação", body = "narigão curvo 日本語 🐈 \\u1234" }
        local joplin = readerui.exporter.targets.joplin
        assert.is.truthy(joplin:makeJsonRequest("http://127.0.0.1/notes", "POST", body))
        assert.is_nil(sent:find("[\128-\255]"))
        assert.are.same(body, rapidjson.decode(sent))
        -- Other targets keep sending plain UTF-8.
        assert.is.truthy(readerui.exporter.targets.readwise:makeJsonRequest("http://127.0.0.1/", "POST", body))
        assert.are.equal(rapidjson.encode(body), sent)
        http.request:revert()
    end)

    it("should fail to export to non configured targets", function()
        local ok = readerui.exporter.targets["joplin"]:export(sample_clippings)
        assert.not_truthy(ok)
        ok = readerui.exporter.targets["readwise"]:export(sample_clippings)
        assert.not_truthy(ok)
    end)

    it("should share clippings as json", function()
        local rapidjson = require("rapidjson")
        local target = readerui.exporter.targets["json"]
        local original_share_text = target.shareText
        local shared_content
        target.shareText = function(_, content)
            shared_content = content
        end

        target:share(sample_clippings.Title1)

        target.shareText = original_share_text
        local decoded = rapidjson.decode(shared_content)
        assert.are.equal("Title1", decoded.title)
        assert.are.equal("Some important stuff 1", decoded.entries[1].text)
        assert.are.equal(2, #decoded.entries)
    end)
end)
