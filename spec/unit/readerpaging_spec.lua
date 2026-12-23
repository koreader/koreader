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

        local function getTotalHeight()
            local states = readerui.view.page_states
            local height = (#states - 1) * readerui.view.page_gap.height
            for _, state in ipairs(states) do
                height = height + state.visible_area.h
            end
            return height
        end

        it("should not skip content when panning down past the end of a page", function()
            readerui:handleEvent(Event:new("SetScrollMode", true))
            readerui.zooming:setZoomMode("pagewidth")
            paging:onGotoPage(5)
            local view = readerui.view
            local top = view.page_states[1]
            local to_page_end = top.page_area.y + top.page_area.h - top.visible_area.y
            paging:onScrollPanRel(to_page_end + view.page_gap.height + 50)
            top = view.page_states[1]
            assert.is.same(6, top.page)
            assert.is.near(50, top.visible_area.y - top.page_area.y, 1)
            assert.is.near(view.visible_area.h, getTotalHeight(), 1)
        end)

        it("should not skip content when panning up past the start of a page", function()
            readerui:handleEvent(Event:new("SetScrollMode", true))
            readerui.zooming:setZoomMode("pagewidth")
            paging:onGotoPage(5)
            local view = readerui.view
            local bottom = view.page_states[#view.page_states]
            local bottom_page = bottom.page
            local to_page_start = bottom.visible_area.y + bottom.visible_area.h - bottom.page_area.y
            paging:onScrollPanRel(-(to_page_start + view.page_gap.height + 50))
            bottom = view.page_states[#view.page_states]
            assert.is.same(bottom_page - 1, bottom.page)
            local hidden = bottom.page_area.y + bottom.page_area.h - bottom.visible_area.y - bottom.visible_area.h
            assert.is.near(50, hidden, 1)
            assert.is.near(view.visible_area.h, getTotalHeight(), 1)
        end)

        it("should not skip content on page turn after hiding the footer at the end of a page", function()
            readerui:handleEvent(Event:new("SetScrollMode", true))
            readerui.zooming:setZoomMode("pagewidth")
            paging:onGotoPage(6)
            local view = readerui.view
            local bottom = view.page_states[#view.page_states]
            paging:onScrollPanRel(-(bottom.visible_area.y + bottom.visible_area.h - bottom.page_area.y))
            bottom = view.page_states[#view.page_states]
            local bottom_page = bottom.page
            -- ReaderView:onReaderFooterVisibilityChange() does this, even past the end of the page.
            bottom.visible_area.h = bottom.visible_area.h + paging.overlap + view.page_gap.height + 20
            paging:onScrollPageRel(1)
            local top = view.page_states[1]
            assert.is.same(bottom_page, top.page)
            assert.is.near(paging.overlap, top.page_area.y + top.page_area.h - top.visible_area.y, 1)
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
