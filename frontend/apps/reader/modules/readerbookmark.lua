local BookmarkBrowser = require("ui/widget/bookmarkbrowser")
local Device = require("device")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local InputContainer = require("ui/widget/container/inputcontainer")
local Menu = require("ui/widget/menu")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local _ = require("gettext")
local T = require("ffi/util").template

local ReaderBookmark = InputContainer:extend{
    display_prefix = BookmarkBrowser.getBookmarkTypePrefix(),
}

function ReaderBookmark:init()
    if G_reader_settings:hasNot("bookmarks_items_per_page") then
        -- The Bookmarks items per page and items' font size can now be
        -- configured. Previously, the ones set for the file browser
        -- were used. Initialize them from these ones.
        local items_per_page = G_reader_settings:readSetting("items_per_page") or Menu.items_per_page_default
        G_reader_settings:saveSetting("bookmarks_items_per_page", items_per_page)
        local items_font_size = G_reader_settings:readSetting("items_font_size")
        if items_font_size and items_font_size ~= Menu.getItemFontSize(items_per_page) then
            -- Keep the user items font size if it's not the default for items_per_page
            G_reader_settings:saveSetting("bookmarks_items_font_size", items_font_size)
        end
    end
    self.items_text = G_reader_settings:readSetting("bookmarks_items_text_type", "note")
    self.items_max_lines = G_reader_settings:readSetting("bookmarks_items_max_lines")

    self.ui.menu:registerToMainMenu(self)
    -- NOP our own gesture handling
    self.ges_events = nil
end

function ReaderBookmark:onGesture() end

-- function ReaderBookmark:registerKeyEvents()
--     Now handled by hotkeys.koplugin:
--     onShowBookmark (B, Shift-Left)
--     onToggleBookmark (Shift-Right)
-- end

function ReaderBookmark:addToMainMenu(menu_items)
    local function genToggleMenuItem(text, setting, separator)
        return {
            text = text,
            checked_func = function()
                return G_reader_settings:isTrue(setting)
            end,
            callback = function()
                G_reader_settings:flipNilOrFalse(setting)
            end,
            separator = separator,
        }
    end

    menu_items.bookmarks = {
        text = _("Bookmarks"),
        callback = function()
            self:onShowBookmark()
        end,
    }
    if not Device:isTouchDevice() and not (Device:hasScreenKB() or Device:hasSymKey()) then
        menu_items.toggle_bookmark = {
            text_func = function()
                return self:isPageBookmarked() and _("Remove bookmark for current page") or _("Bookmark current page")
            end,
            callback = function()
                self:onToggleBookmark()
            end,
       }
    end
    if self.ui.paging then
        menu_items.bookmark_browsing_mode = {
            text = _("Bookmark browsing mode"),
            checked_func = function()
                return self.ui.paging.bookmark_flipping_mode
            end,
            check_callback_closes_menu = true,
            callback = function(touchmenu_instance)
                self.ui.paging:onToggleBookmarkFlipping()
                touchmenu_instance:closeMenu()
            end,
        }
    end
    menu_items.annotations_settings = {
        text = _("Annotations"),
        sub_item_table = {
            genToggleMenuItem(_("Save full chapter titles in annotations"), "bookmark_full_chapter"),
            genToggleMenuItem(_("Prompt to add note to page bookmark"), "bookmark_prompt", true),
            -- separator
            genToggleMenuItem(_("Export annotations on book closing"), "annotations_export_on_closing"),
            genToggleMenuItem(_("Keep all annotations on import"), "annotations_export_keep_all_on_import"),
            {
                text_func = function()
                    return T(_("Export / import folder: %1"),
                        G_reader_settings:readSetting("annotations_export_folder") or _("book metadata folder"))
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local title_header = _("Current annotations export folder:")
                    local default_path = DocSettings:getSidecarDir(self.document.file)
                    local current_path = G_reader_settings:readSetting("annotations_export_folder") or default_path
                    local caller_callback = function(path)
                        if path == default_path then
                            G_reader_settings:delSetting("annotations_export_folder")
                        else
                            G_reader_settings:saveSetting("annotations_export_folder", path)
                        end
                        touchmenu_instance:updateItems()
                    end
                    filemanagerutil.showChooseDialog(title_header, caller_callback, current_path, default_path)
                end,
            },
        },
    }
    menu_items.bookmarks_settings = {
        text = _("Bookmark browser"),
        sub_item_table = {
            {
                text_func = function()
                    return T(_("Max lines per bookmark: %1"), self.items_max_lines or _("disabled"))
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local default_value = 4
                    UIManager:show(SpinWidget:new{
                        title_text = _("Max lines per bookmark"),
                        info_text = _("Set maximum number of lines to enable flexible item heights."),
                        value = self.items_max_lines or default_value,
                        value_min = 1,
                        value_max = 10,
                        default_value = default_value,
                        ok_always_enabled = true,
                        callback = function(spin)
                            G_reader_settings:saveSetting("bookmarks_items_max_lines", spin.value)
                            self.items_max_lines = spin.value
                            touchmenu_instance:updateItems()
                        end,
                        extra_text = _("Disable"),
                        extra_callback = function()
                            G_reader_settings:delSetting("bookmarks_items_max_lines")
                            self.items_max_lines = nil
                            touchmenu_instance:updateItems()
                        end,
                    })
                end,
            },
            {
                text_func = function()
                    local curr_perpage = self.items_max_lines and _("flexible")
                        or G_reader_settings:readSetting("bookmarks_items_per_page")
                    return T(_("Bookmarks per page: %1"), curr_perpage)
                end,
                enabled_func = function()
                    return not self.items_max_lines
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local curr_perpage = G_reader_settings:readSetting("bookmarks_items_per_page")
                    UIManager:show(SpinWidget:new{
                        title_text = _("Bookmarks per page"),
                        value = curr_perpage,
                        value_min = 6,
                        value_max = 24,
                        default_value = Menu.items_per_page_default,
                        callback = function(spin)
                            G_reader_settings:saveSetting("bookmarks_items_per_page", spin.value)
                            touchmenu_instance:updateItems()
                        end,
                    })
                end,
            },
            {
                text_func = function()
                    local curr_perpage = G_reader_settings:readSetting("bookmarks_items_per_page")
                    local default_font_size = Menu.getItemFontSize(curr_perpage)
                    local curr_font_size = G_reader_settings:readSetting("bookmarks_items_font_size", default_font_size)
                    return T(_("Bookmark font size: %1"), curr_font_size)
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local curr_perpage = G_reader_settings:readSetting("bookmarks_items_per_page")
                    local default_font_size = Menu.getItemFontSize(curr_perpage)
                    local curr_font_size = G_reader_settings:readSetting("bookmarks_items_font_size", default_font_size)
                    UIManager:show(SpinWidget:new{
                        title_text = _("Bookmark font size"),
                        value = curr_font_size,
                        value_min = 10,
                        value_max = 72,
                        default_value = default_font_size,
                        callback = function(spin)
                            G_reader_settings:saveSetting("bookmarks_items_font_size", spin.value)
                            touchmenu_instance:updateItems()
                        end,
                    })
                end,
            },
            {
                text = _("Shrink bookmark font size to fit more text"),
                enabled_func = function()
                    return not self.items_max_lines
                end,
                checked_func = function()
                    return not self.items_max_lines and G_reader_settings:isTrue("bookmarks_items_multilines_show_more_text")
                end,
                callback = function()
                    G_reader_settings:flipNilOrFalse("bookmarks_items_multilines_show_more_text")
                end,
                separator = true,
            },
            -- separator
            genToggleMenuItem(_("Show separator between items"), "bookmarks_items_show_separator"),
            {
                text_func = function()
                    return T(_("Show in items: %1"), self:genShowInItemsMenuItems())
                end,
                sub_item_table = {
                    self:genShowInItemsMenuItems("text"),
                    self:genShowInItemsMenuItems("all"),
                    self:genShowInItemsMenuItems("note", true),
                    -- separator
                    {
                        text = _("type"),
                        checked_func = function()
                            return G_reader_settings:nilOrTrue("bookmarks_items_show_prefix_type")
                        end,
                        callback = function()
                            G_reader_settings:flipNilOrTrue("bookmarks_items_show_prefix_type")
                        end,
                    },
                    {
                        text = _("style"),
                        enabled_func = function()
                            return G_reader_settings:nilOrTrue("bookmarks_items_show_prefix_type")
                        end,
                        checked_func = function()
                            return G_reader_settings:nilOrTrue("bookmarks_items_show_prefix_type") and
                                   G_reader_settings:isTrue("bookmarks_items_show_prefix_style")
                        end,
                        callback = function()
                            G_reader_settings:flipTrue("bookmarks_items_show_prefix_style")
                        end,
                    },
                    {
                        text = _("date/time"),
                        checked_func = function()
                            return G_reader_settings:nilOrTrue("bookmarks_items_show_prefix_date")
                        end,
                        callback = function()
                            G_reader_settings:flipNilOrTrue("bookmarks_items_show_prefix_date")
                        end,
                    },
                    {
                        text = _("Shorten date/time"),
                        enabled_func = function()
                            return G_reader_settings:nilOrTrue("bookmarks_items_show_prefix_date")
                        end,
                        checked_func = function()
                            return G_reader_settings:nilOrTrue("bookmarks_items_show_prefix_date") and
                                   G_reader_settings:isTrue("bookmarks_items_show_prefix_date_short")
                        end,
                        callback = function()
                            G_reader_settings:flipTrue("bookmarks_items_show_prefix_date_short")
                        end,
                    },
                },
                separator = true,
            },
            -- separator
            genToggleMenuItem(_("Show highlight colors"), "bookmarks_items_show_color"),
            {
                text = _("Also show default highlight color"),
                enabled_func = function()
                    return G_reader_settings:isTrue("bookmarks_items_show_color")
                end,
                checked_func = function()
                    return G_reader_settings:isTrue("bookmarks_items_show_color") and
                           G_reader_settings:isTrue("bookmarks_items_show_color_default")
                end,
                callback = function()
                    G_reader_settings:flipNilOrFalse("bookmarks_items_show_color_default")
                end,
            },
            {
                text = _("Show color in side line"),
                enabled_func = function()
                    return G_reader_settings:isTrue("bookmarks_items_show_color")
                end,
                checked_func = function()
                    return G_reader_settings:isTrue("bookmarks_items_show_color") and
                           G_reader_settings:isTrue("bookmarks_items_show_color_side_line")
                end,
                callback = function()
                    G_reader_settings:flipNilOrFalse("bookmarks_items_show_color_side_line")
                end,
            },
        },
    }
    menu_items.bookmark_search = {
        text = _("Bookmark search"),
        enabled_func = function()
            return self.ui.annotation:hasAnnotations()
        end,
        callback = function()
            self:onSearchBookmark()
        end,
    }
end

function ReaderBookmark:genShowInItemsMenuItems(value, separator)
    local strings = {
        text = _("highlighted text"),
        all  = _("highlighted text and note"),
        note = _("note if set, otherwise highlighted text"),
    }
    if value == nil then
        value = G_reader_settings:readSetting("bookmarks_items_text_type", "note")
        return strings[value]
    end
    return {
        text = strings[value],
        checked_func = function()
            return self.items_text == value
        end,
        radio = true,
        callback = function()
            self.items_text = value
            G_reader_settings:saveSetting("bookmarks_items_text_type", value)
        end,
        separator = separator,
    }
end

-- page bookmarks, dogear

function ReaderBookmark:onToggleBookmark()
    self:toggleBookmark()
    self.view.dogear:onSetDogearVisibility(not self.view.dogear_visible)
    -- Refresh the dogear first, because it might inherit ReaderUI refresh hints.
    UIManager:setDirty(self.view.dialog, function()
        return "ui",
        self.view.dogear:getRefreshRegion()
    end)
    self.view.footer:maybeUpdateFooter({ "bookmark_count" })
    return true
end

function ReaderBookmark:toggleBookmark(pageno)
    local pn_or_xp, item
    if pageno then
        if self.ui.rolling then
            pn_or_xp = self.document:getPageXPointer(pageno)
        else
            pn_or_xp = pageno
        end
    else
        pn_or_xp = self:getCurrentPageNumber()
    end
    local index = self:getDogearBookmarkIndex(pn_or_xp)
    if index then
        item = table.remove(self.ui.annotation.annotations, index)
        index = -index
    else
        local text
        local chapter = self.ui.toc:getTocTitleByPage(pn_or_xp)
        if chapter == "" then
            chapter = nil
        else
            -- @translators In which chapter title (%1) a note is found.
            text = T(_("in %1"), chapter)
        end
        item = {
            page = pn_or_xp,
            text = text,
            chapter = chapter,
        }
        index = self.ui.annotation:addItem(item)
        if G_reader_settings:isTrue("bookmark_prompt") then
            self:setBookmarkNote(index)
        end
    end
    self.ui:handleEvent(Event:new("AnnotationsModified", { item, index_modified = index }))
end

function ReaderBookmark:setDogearVisibility(pn_or_xp)
    local visible = self:isPageBookmarked(pn_or_xp)
    self.view.dogear:onSetDogearVisibility(visible)
end

function ReaderBookmark:isPageBookmarked(pn_or_xp)
    local page = pn_or_xp or self:getCurrentPageNumber()
    return self:getDogearBookmarkIndex(page) and true or false
end

function ReaderBookmark:isBookmarkInPageOrder(a, b)
    local a_page = self:getBookmarkPageNumber(a)
    local b_page = self:getBookmarkPageNumber(b)
    if a_page == b_page then -- have page bookmarks before highlights
        return not a.drawer
    end
    return a_page < b_page
end

function ReaderBookmark:getDogearBookmarkIndex(pn_or_xp)
    local doesMatch
    if self.ui.paging then
        doesMatch = function(page)
            return page == pn_or_xp
        end
    else
        local pn_or_xp_page = self.document:getPageFromXPointer(pn_or_xp)
        doesMatch = function(page)
            return self.document:getPageFromXPointer(page) == pn_or_xp_page
        end
    end
    local _middle
    local _start, _end = 1, #self.ui.annotation.annotations
    while _start <= _end do
        _middle = bit.rshift(_start + _end, 1)
        local v = self.ui.annotation.annotations[_middle]
        if not v.drawer and doesMatch(v.page) then
            return _middle
        elseif self:isBookmarkInPageOrder({page = pn_or_xp}, v) then
            _end = _middle - 1
        else
            _start = _middle + 1
        end
    end
end

-- remove, update bookmark

function ReaderBookmark:removeItem(item, index)
    if item.drawer then
        self.ui.highlight:deleteHighlight(index) -- will call ReaderBookmark:removeItemByIndex()
    else -- dogear bookmark, update it in case we removed a bookmark for current page
        self:removeItemByIndex(index)
        self:setDogearVisibility(self:getCurrentPageNumber())
    end
end

function ReaderBookmark:removeItemByIndex(index)
    local item = table.remove(self.ui.annotation.annotations, index)
    if item.note then
        self.ui:handleEvent(Event:new("AnnotationsModified", { item, nb_notes_added = -1, index_modified = -index }))
    elseif item.drawer then
        self.ui:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = -1, index_modified = -index }))
    end
    self.view.footer:maybeUpdateFooter({ "bookmark_count" })
end

-- navigation

function ReaderBookmark:onPageUpdate(pageno)
    local pn_or_xp = self.ui.paging and pageno or self.document:getXPointer()
    self:setDogearVisibility(pn_or_xp)
end

function ReaderBookmark:onPosUpdate(pos)
    local pn_or_xp = self.document:getXPointer()
    self:setDogearVisibility(pn_or_xp)
end

function ReaderBookmark:getNextBookmarkedPage(pn_or_xp, page_bookmark_only)
    local pageno = self:getBookmarkPageNumber({page = pn_or_xp})
    for i = 1, #self.ui.annotation.annotations do
        local item = self.ui.annotation.annotations[i]
        if (not page_bookmark_only or not item.drawer) and pageno < self:getBookmarkPageNumber(item) then
            return item.page
        end
    end
end

function ReaderBookmark:getPreviousBookmarkedPage(pn_or_xp, page_bookmark_only)
    local pageno = self:getBookmarkPageNumber({page = pn_or_xp})
    for i = #self.ui.annotation.annotations, 1, -1 do
        local item = self.ui.annotation.annotations[i]
        if (not page_bookmark_only or not item.drawer) and pageno > self:getBookmarkPageNumber(item) then
            return item.page
        end
    end
end

function ReaderBookmark:getFirstBookmarkedPage(pn_or_xp)
    if #self.ui.annotation.annotations > 0 then
        local pageno = self:getBookmarkPageNumber({page = pn_or_xp})
        local item = self.ui.annotation.annotations[1]
        if pageno > self:getBookmarkPageNumber(item) then
            return item.page
        end
    end
end

function ReaderBookmark:getLastBookmarkedPage(pn_or_xp)
    if #self.ui.annotation.annotations > 0 then
        local pageno = self:getBookmarkPageNumber({page = pn_or_xp})
        local item = self.ui.annotation.annotations[#self.ui.annotation.annotations]
        if pageno < self:getBookmarkPageNumber(item) then
            return item.page
        end
    end
end

function ReaderBookmark:gotoBookmark(pn_or_xp, marker_xp)
    if pn_or_xp then
        local event = self.ui.paging and "GotoPage" or "GotoXPointer"
        self.ui:handleEvent(Event:new(event, pn_or_xp, marker_xp))
    end
    return true
end

function ReaderBookmark:onGotoPreviousBookmark(pn_or_xp)
    return self:gotoBookmark(self:getPreviousBookmarkedPage(pn_or_xp))
end

function ReaderBookmark:onGotoNextBookmark(pn_or_xp)
    return self:gotoBookmark(self:getNextBookmarkedPage(pn_or_xp))
end

function ReaderBookmark:onGotoPreviousBookmarkFromPage(add_current_location_to_stack)
    if add_current_location_to_stack ~= false then -- nil or true
        self.ui.link:addCurrentLocationToStack()
    end
    local pn_or_xp = self:getCurrentPageNumber()
    return self:gotoBookmark(self:getPreviousBookmarkedPage(pn_or_xp))
end

function ReaderBookmark:onGotoNextBookmarkFromPage(add_current_location_to_stack)
    if add_current_location_to_stack ~= false then -- nil or true
        self.ui.link:addCurrentLocationToStack()
    end
    local pn_or_xp = self:getCurrentPageNumber()
    return self:gotoBookmark(self:getNextBookmarkedPage(pn_or_xp))
end

function ReaderBookmark:onGotoFirstBookmark(add_current_location_to_stack)
    if add_current_location_to_stack ~= false then -- nil or true
        self.ui.link:addCurrentLocationToStack()
    end
    local pn_or_xp = self:getCurrentPageNumber()
    return self:gotoBookmark(self:getFirstBookmarkedPage(pn_or_xp))
end

function ReaderBookmark:onGotoLastBookmark(add_current_location_to_stack)
    if add_current_location_to_stack ~= false then -- nil or true
        self.ui.link:addCurrentLocationToStack()
    end
    local pn_or_xp = self:getCurrentPageNumber()
    return self:gotoBookmark(self:getLastBookmarkedPage(pn_or_xp))
end

-- bookmarks misc info, helpers

function ReaderBookmark:getCurrentPageNumber()
    return self.ui.paging and self.view.state.page or self.document:getXPointer()
end

function ReaderBookmark:getBookmarkPageNumber(bookmark)
    return self.ui.paging and bookmark.page or self.document:getPageFromXPointer(bookmark.page)
end

function ReaderBookmark:getLatestBookmark()
    local latest_bookmark, latest_bookmark_idx
    local latest_bookmark_datetime = "0"
    for i, v in ipairs(self.ui.annotation.annotations) do
        if v.datetime > latest_bookmark_datetime then
            latest_bookmark_datetime = v.datetime
            latest_bookmark = v
            latest_bookmark_idx = i
        end
    end
    return latest_bookmark, latest_bookmark_idx
end

function ReaderBookmark:getBookmarkedPages()
    local pages = {}
    for _, bm in ipairs(self.ui.annotation.annotations) do
        local page = self:getBookmarkPageNumber(bm)
        local btype = BookmarkBrowser.getBookmarkType(bm)
        if not pages[page] then
            pages[page] = {}
        end
        if not pages[page][btype] then
            pages[page][btype] = true
        end
    end
    return pages
end

function ReaderBookmark:getBookmarkPageString(page)
    if self.ui.rolling then
        if self.ui.pagemap and self.ui.pagemap:wantsPageLabels() then
            return self.ui.pagemap:getXPointerPageLabel(page, true)
        end
        page = self.document:getPageFromXPointer(page)
    end
    if self.document:hasHiddenFlows() then
        local flow = self.document:getPageFlow(page)
        page = self.document:getPageNumberInFlow(page)
        if flow > 0 then
            page = T("[%1]%2", page, flow)
        end
    end
    return tostring(page)
end

function ReaderBookmark:isBookmarkAutoText(bookmark)
    -- old bookmarks only
    if bookmark.text == "" or bookmark.text == bookmark.notes then
        return true
    end
    local page = self:getBookmarkPageString(bookmark.page)
    local auto_text = T(_("Page %1 %2 @ %3"), page, bookmark.notes, bookmark.datetime)
    return bookmark.text == auto_text
end

-- bookmark list, dialogs

function ReaderBookmark:onShowBookmark() -- ReaderMenu, Dispatcher
    BookmarkBrowser:new{ ui = self.ui }:show()
    return true
end

function ReaderBookmark:onSearchBookmark() -- ReaderMenu, Dispatcher
    BookmarkBrowser:new{ ui = self.ui }:showSearchDialog()
    return true
end

function ReaderBookmark:showBookmarkDetails(index) -- ReaderHighlight
    BookmarkBrowser:new{ ui = self.ui }:showBookmarkDetails(index)
end

function ReaderBookmark:setBookmarkNote(index, is_new_note, new_note) -- ReaderHighlight
    BookmarkBrowser:new{ ui = self.ui }:editBookmarkNote(index, nil, is_new_note, new_note)
end

return ReaderBookmark
