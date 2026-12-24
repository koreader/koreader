describe("Readerpaging module", function()
    local sample_pdf = "spec/front/unit/data/sample.pdf"
    local readerui, Event, DocumentRegistry, ReaderUI, Screen
    local paging

    setup(function()
        require("commonrequire")
        disable_plugins()
        Event = require("ui/event")
        DocumentRegistry = require("document/documentregistry")
        ReaderUI = require("apps/reader/readerui")
        Screen = require("device").screen
    end)

    describe("Page mode", function()
        setup(function()
            readerui = ReaderUI:new{
                dimen = Screen:getSize(),
                document = DocumentRegistry:openDocument(sample_pdf),
            }
            paging = readerui.paging
        end)
        teardown(function()
            readerui:closeDocument()
            readerui:onClose()
        end)

        it("should emit EndOfBook event at the end", function()
            readerui:handleEvent(Event:new("SetScrollMode", false))
            readerui.zooming:setZoomMode("pageheight")
            paging:onGotoPage(readerui.document:getPageCount())
            local called = false
            readerui.onEndOfBook = function()
                called = true
            end
            paging:onGotoViewRel(1)
            assert.is.truthy(called)
            readerui.onEndOfBook = nil
        end)

        it("should restore the viewport when leaving skim mode on the same page", function()
            readerui:handleEvent(Event:new("SetScrollMode", false))
            readerui.zooming:setZoomMode("content")
            local view = readerui.view
            local x, y = view.visible_area.x, view.visible_area.y
            local w, h = view.visible_area.w, view.visible_area.h

            paging:enterSkimMode()
            assert.is.truthy(paging.skim_backup)

            paging:exitSkimMode()
            assert.is_nil(paging.skim_backup)
            assert.is.same(x, view.visible_area.x)
            assert.is.same(y, view.visible_area.y)
            assert.is.same(w, view.visible_area.w)
            assert.is.same(h, view.visible_area.h)
        end)

        it("should keep the manual zoom factor on page turn", function()
            G_reader_settings:saveSetting("kopt_zoom_factor", 2)
            readerui.document.configurable.zoom_mode_genus = 0
            readerui.document.configurable.zoom_factor = 0.7
            readerui:handleEvent(Event:new("DefineZoom"))
            paging:onGotoPage(2)
            assert.is.near(0.7, readerui.zooming:getNumberOf("columns"), 0.001)
            G_reader_settings:delSetting("kopt_zoom_factor")
        end)
    end)

    describe("Scroll mode", function()
        setup(function()
            local purgeDir = require("ffi/util").purgeDir
            local DocSettings = require("docsettings")
            purgeDir(DocSettings:getSidecarDir(sample_pdf))
            os.remove(DocSettings:getHistoryPath(sample_pdf))

            readerui = ReaderUI:new{
                dimen = Screen:getSize(),
                document = DocumentRegistry:openDocument(sample_pdf),
            }
            paging = readerui.paging
        end)
        teardown(function()
            readerui:closeDocument()
            readerui:onClose()
        end)

        it("should emit EndOfBook event at the end", function()
            paging.page_positions = {}
            readerui:handleEvent(Event:new("SetScrollMode", true))
            paging:onGotoPage(readerui.document:getPageCount())
            readerui.zooming:setZoomMode("pageheight")
            local called = false
            readerui.onEndOfBook = function()
                called = true
            end
            paging:onGotoViewRel(1)
            paging:onGotoViewRel(1)
            assert.is.truthy(called)
            readerui.onEndOfBook = nil
        end)

        it("should carry the pan offset over page boundaries", function()
            readerui:handleEvent(Event:new("SetScrollMode", true))
            readerui.zooming:setZoomMode("pagewidth")
            paging:onGotoPage(5)
            local view = readerui.view
            local before = view.page_states[1].visible_area:copy()
            local dist = view.page_states[1].page_area.h + view.page_gap.height + 50
            paging:onScrollPanRel(dist)
            assert.is.same(6, view.page_states[1].page)
            assert.is.near(50, view.page_states[1].visible_area.y, 1)
            paging:onScrollPanRel(-dist)
            assert.is.same(5, view.page_states[1].page)
            assert.is.same(before, view.page_states[1].visible_area)
        end)

        it("should not skip content on page turn after hiding the footer at a page end", function()
            paging:onGotoPage(6)
            local view = readerui.view
            local bottom = view.page_states[1]
            paging:onScrollPanRel(bottom.page_area.h - bottom.visible_area.h)
            bottom = view.page_states[1]
            -- as ReaderView:onReaderFooterVisibilityChange() does, past the end of the page
            bottom.visible_area.h = bottom.visible_area.h + 2 * paging.overlap
            paging:onScrollPageRel(1)
            local top = view.page_states[1]
            assert.is.same(6, top.page)
            assert.is.near(paging.overlap, top.page_area.h - top.visible_area.y, 1)
        end)
    end)

    describe("Scroll mode", function()

        setup(function()
            readerui = ReaderUI:new{
                dimen = Screen:getSize(),
                document = DocumentRegistry:openDocument("spec/front/unit/data/djvu3spec.djvu"),
            }
            paging = readerui.paging
        end)

        teardown(function()
            readerui:closeDocument()
            readerui:onClose()
        end)

        it("should scroll backward on the first page without crash", function()
            paging:onScrollPanRel(-100)
        end)

        it("should scroll forward on the last page without crash", function()
            paging:onGotoPage(readerui.document:getPageCount())
            paging:onScrollPanRel(120)
            paging:onScrollPanRel(-1)
            paging:onScrollPanRel(120)
        end)
    end)
end)
