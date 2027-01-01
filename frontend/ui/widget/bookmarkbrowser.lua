local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local BookList = require("ui/widget/booklist")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonSelector = require("ui/widget/buttonselector")
local CheckButton = require("ui/widget/checkbutton")
local ConfirmBox = require("ui/widget/confirmbox")
local DocSettings = require("docsettings")
local DocumentRegistry = require("document/documentregistry")
local Event = require("ui/event")
local EventListener = require("ui/widget/eventlistener")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local PathChooser = require("ui/widget/pathchooser")
local ReaderAnnotation = require("apps/reader/modules/readerannotation")
local ReaderHighlight = require("apps/reader/modules/readerhighlight")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local _ = require("gettext")
local N_ = _.ngettext
local Screen = require("device").screen
local T = ffiUtil.template

local EN_SPACE  = "\u{2002}"
local CHECKMARK = "\u{2713}"
local SEPARATOR = " • "
local STYLE_PREFIX = {
    lighten    = "\u{2592}\u{2002}", -- 'medium shade'
    underscore = "\u{F0CD}\u{2002}", -- 'underlined U'
    strikeout  = "\u{F0CC}\u{2002}", -- 'striked-through S'
    invert     = "\u{1F178}\u{2002}", -- 'inverted I'
}
local TYPE_PREFIX = {
    highlight = "\u{2592}\u{2002}", -- 'medium shade'
    note      = "\u{F040}\u{2002}", -- 'pencil'
    bookmark  = "\u{F097}\u{2002}", -- 'empty bookmark'
}
local TYPE_STRING = {
    highlight = _("Highlights"),
    note      = _("Notes"),
    bookmark  = _("Page bookmarks"),
}
local SORT_STRING = {
    page         = _("page number"),
    date         = _("date created"),
    date_updated = _("date modified"),
}
local SORT_DATE_KEY = { -- in annotation
    date         = "datetime",
    date_updated = "datetime_updated",
}
local SOURCE_STRING = {
    history                = _("History"),
    collections            = _("Collections"),
    selected_files         = _("Selected files"),
    metadata_archive       = _("Book metadata archive"),
    home_folder            = _("Home folder"),
    home_folder_subfolders = _("Home folder with subfolders"),
    folder                 = _("Folder"),
    folder_subfolders      = _("Folder with subfolders"),
}

local function makeBold(str)
    return str and TextBoxWidget.PTF_BOLD_START .. str .. TextBoxWidget.PTF_BOLD_END or ""
end

local function tableValueSize(t)
    if type(t) == "table" then
        local key = next(t)
        if next(t, key) then
            return nil, util.tableSize(t)
        end
        return key, 1
    end
    return t
end

local function tableMatch(t, str)
    if type(t) == "table" then
        return t[str]
    end
    return t == str
end

local function getBookmarkType(bookmark)
    if bookmark.drawer then
        if bookmark.note then
            return "note"
        end
        return "highlight"
    end
    return "bookmark"
end

local BookmarkBrowser = EventListener:extend{
    ui = nil, -- must be passed by the caller
}

function BookmarkBrowser.getBookmarkType(bookmark)
    return getBookmarkType(bookmark)
end

function BookmarkBrowser.getBookmarkTypePrefix()
    return TYPE_PREFIX
end

-- bookmark source

function BookmarkBrowser:showSourceDialog(force_show_dialog)
    local home_dir = self.ui.folder_shortcuts:expandPath("%H%")
    local default_source = G_reader_settings:readSetting("bookmarks_browser_source")
    local source_dialog

    local function fetch_and_show_bookmarks(self_source_key, fetch_func_or_folder, subfolders)
        UIManager:close(source_dialog)
        UIManager:show(InfoMessage:new{
            text = _("Fetching bookmarks…"),
            timeout = 0.1,
        })
        UIManager:nextTick(function()
            local books = {}
            if type(fetch_func_or_folder) == "function" then
                fetch_func_or_folder(books)
            else
                util.findFiles(fetch_func_or_folder, function(file)
                    books[file] = DocumentRegistry:hasProvider(file) or nil
                end, subfolders)
            end
            if self.bm_list then
                self.bm_list:onClose()
            end
            self.source_key = self_source_key
            self:show(books)
        end)
    end

    local sources = {
        history = {
            text = SOURCE_STRING["history"],
            callback = function()
                fetch_and_show_bookmarks("history", function(books)
                    for _, v in ipairs(require("readhistory").hist) do
                        books[v.file] = v.select_enabled or nil
                    end
                end)
            end,
        },
        collections = {
            text = SOURCE_STRING["collections"],
            callback = function(saved_collections)
                local caller_callback = function(selected_collections)
                    if default_source and default_source.collections then
                        default_source.collections = selected_collections
                    end
                    fetch_and_show_bookmarks("collections", function(books)
                        for coll_name in pairs(selected_collections) do
                            for file in pairs(require("readcollection").coll[coll_name]) do
                                books[file] = true
                            end
                        end
                    end)
                end
                if saved_collections and saved_collections ~= true then
                    caller_callback(saved_collections)
                else
                    self.ui.collections:onShowCollList({}, caller_callback, true)
                end
            end,
        },
        selected_files = {
            text = SOURCE_STRING["selected_files"],
            enabled = self.ui.selected_files ~= nil,
            callback = function()
                fetch_and_show_bookmarks("selected_files", function(books)
                    for file in pairs(self.ui.selected_files) do
                        books[file] = true
                    end
                end)
            end,
        },
        metadata_archive = {
            text = SOURCE_STRING["metadata_archive"],
            enabled = G_reader_settings:has("document_metadata_arc_folder"),
            callback = function()
                fetch_and_show_bookmarks("metadata_archive", function(books)
                    util.findFiles(G_reader_settings:readSetting("document_metadata_arc_folder"), function(fullpath, filename)
                        if filename:match("%.lua$") then
                            books[fullpath] = true
                        end
                    end, false)
                end)
            end,
        },
        home_folder = {
            text = SOURCE_STRING["home_folder"],
            enabled = home_dir ~= nil,
            callback = function()
                fetch_and_show_bookmarks("home_folder", home_dir, false)
            end,
        },
        home_folder_subfolders = {
            text = SOURCE_STRING["home_folder_subfolders"],
            enabled = home_dir ~= nil,
            callback = function()
                fetch_and_show_bookmarks("home_folder_subfolders", home_dir, true)
            end,
        },
        folder = {
            text = SOURCE_STRING["folder"],
            callback = function(saved_folder)
                if saved_folder and saved_folder ~= true then
                    fetch_and_show_bookmarks("folder", saved_folder, false)
                else
                    UIManager:show(PathChooser:new{
                        select_file = false,
                        path = home_dir,
                        onConfirm = function(path)
                            if default_source and default_source.folder then
                                default_source.folder = path
                            end
                            fetch_and_show_bookmarks("folder", path, false)
                        end,
                    })
                end
            end,
        },
        folder_subfolders = {
            text = SOURCE_STRING["folder_subfolders"],
            callback = function(saved_folder)
                if saved_folder and saved_folder ~= true then
                    fetch_and_show_bookmarks("folder_subfolders", saved_folder, true)
                else
                    UIManager:show(PathChooser:new{
                        select_file = false,
                        path = home_dir,
                        onConfirm = function(path)
                            if default_source and default_source.folder_subfolders then
                                default_source.folder_subfolders = path
                            end
                            fetch_and_show_bookmarks("folder_subfolders", path, true)
                        end,
                    })
                end
            end,
        },
    }

    if not force_show_dialog and default_source then
        local default_source_key, default_source_value = next(default_source)
        if sources[default_source_key].enabled ~= false then
             -- show bookmarks immediately, without source dialog
            sources[default_source_key].callback(default_source_value)
            return
        end
    end

    -- show source dialog
    local function gen_source_button(source_key)
        local is_default_source_key = default_source and default_source[source_key]
        return {{
            text = is_default_source_key and sources[source_key].text .. "   ★" or sources[source_key].text,
            enabled = sources[source_key].enabled,
            checked_func = function()
                return source_key == self.source_key
            end,
            no_refresh_checkmark = true,
            callback = function() -- fetch and show bookmark list
                sources[source_key].callback()
            end,
            hold_callback = function() -- toggle default source
                if is_default_source_key then
                    G_reader_settings:delSetting("bookmarks_browser_source")
                else
                    -- for selected_collections/folder: the callback will choose and save it instead of "true"
                    G_reader_settings:saveSetting("bookmarks_browser_source", { [source_key] = true })
                end
                UIManager:close(source_dialog)
                self:showSourceDialog(true)
            end,
        }}
    end
    source_dialog = ButtonDialog:new{
        title = _("Book source"),
        title_align = "center",
        width_factor = 0.8,
        buttons = {
            gen_source_button("history"),
            gen_source_button("collections"),
            gen_source_button("selected_files"),
            gen_source_button("metadata_archive"),
            gen_source_button("home_folder"),
            gen_source_button("home_folder_subfolders"),
            gen_source_button("folder"),
            gen_source_button("folder_subfolders"),
        },
    }
    UIManager:show(source_dialog)
end

-- bookmark list

function BookmarkBrowser:show(files, filter_table)
    self.items_per_page = G_reader_settings:readSetting("bookmarks_items_per_page")
        or G_reader_settings:readSetting("items_per_page") or Menu.items_per_page_default
    self.items_font_size = G_reader_settings:readSetting("bookmarks_items_font_size")
        or G_reader_settings:readSetting("items_font_size") or Menu.getItemFontSize(self.items_per_page)
    self.items_text = G_reader_settings:readSetting("bookmarks_items_text_type") or "note"
    self.items_max_lines = G_reader_settings:readSetting("bookmarks_items_max_lines")
    self.multilines_show_more_text = G_reader_settings:isTrue("bookmarks_items_multilines_show_more_text")
    self.line_color = G_reader_settings:isTrue("bookmarks_items_show_separator")
        and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_WHITE
    self.sorting_mode = G_reader_settings:readSetting("bookmarks_items_sorting") or "page"
    self.sorting_date_key = SORT_DATE_KEY[self.sorting_mode]
    self.is_reverse_sorting = G_reader_settings:isTrue("bookmarks_items_reverse_sorting")

    self.bookmarks_items_show_style = G_reader_settings:isTrue("bookmarks_items_show_prefix_style")
    self.prefix_type = (G_reader_settings:nilOrTrue("bookmarks_items_show_prefix_type") or self.bookmarks_items_show_style)
        and {
            highlight = TYPE_PREFIX["highlight"],
            note      = TYPE_PREFIX["note"],
            bookmark  = TYPE_PREFIX["bookmark"],
        }
        or {
            highlight = "",
            note      = "",
            bookmark  = "",
        }
    self.prefix_date = G_reader_settings:nilOrTrue("bookmarks_items_show_prefix_date")
    self.prefix_date_short = G_reader_settings:isTrue("bookmarks_items_show_prefix_date_short")

    self.hl_color_name = G_reader_settings:readSetting("highlight_color")
        or (Screen:isColorEnabled() and "yellow" or "gray") -- see ReaderView
    self.hl_color = ReaderHighlight:getHighlightColor(self.hl_color_name, nil, true)
    self.bookmarks_items_show_color = G_reader_settings:isTrue("bookmarks_items_show_color")
    self.bookmarks_items_show_color_default = G_reader_settings:isTrue("bookmarks_items_show_color_default") or nil
    self.bookmarks_items_show_color_side_line =
        (self.bookmarks_items_show_color and G_reader_settings:isTrue("bookmarks_items_show_color_side_line")) or nil

    self.books = self:getBookList(files)
    self.books_updated = {}
    self.books_filter_table = {}
    if not self.source_key then -- from file popup dialog
        if self.books[1] and self.books[1].is_archived then
            self.source_key = "metadata_archive"
        else
            self.source_key = "selected_files"
        end
    end
    self.filter_table = G_reader_settings:readSetting("bookmarks_browser_filter") or {}
    if type(self.filter_table.type) == "string" then -- backward compatibility
        self.filter_table.type = { [self.filter_table.type] = true }
    end
    if filter_table then
        self.filter_table.search_string = filter_table.search_string
        self.filter_table.search_case_sensitive = filter_table.search_case_sensitive
    end
    self.filter_table.enabled_books_nb = #self.books
    self.bm_list = Menu:new{
        subtitle = "",
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        items_per_page = self.items_per_page,
        items_font_size = self.items_font_size,
        items_max_lines = self.items_max_lines,
        multilines_show_more_text = self.multilines_show_more_text,
        line_color = self.line_color,
        title_bar_left_icon = "appbar.menu",
        onLeftButtonTap = function()
            if self.select_count then
                self:showSelectDialog()
            else
                self:showBookmarkListMenu()
            end
        end,
        onLeftButtonHold = function()
            self:toggleSelectMode()
        end,
        onMenuSelect = function(self_menu, item)
            self:onMenuSelect(item)
        end,
        onMenuHold = function(self_menu, item)
            self:onMenuHold(item)
        end,
        search_callback = function(search_string)
            self:showSearchDialog(search_string)
        end,
        close_callback = function()
            self:close()
        end,
    }
    self:updateBookmarkList()
    if self.is_single then
        local idx = self.sorting_mode == "page" and self.curr_page_index_filtered
            or (self.is_reverse_sorting and 1 or #self.bm_list.item_table) -- most recent
        self.bm_list:switchItemTable(nil, nil, idx)
    end
    UIManager:show(self.bm_list)
end

function BookmarkBrowser:close()
    -- update books, except currently open book
    for book, count in pairs(self.books_updated) do
        if book.is_archived then
            local arc_settings = LuaSettings:open(book.file)
            arc_settings.data = book.doc_settings.data
            arc_settings:flush()
        else
            book.doc_settings:flush()
            if count > 0 and self.ui.statistics then
                local highlights_nb, notes_nb = ReaderAnnotation:getNumberOfHighlightsAndNotes(book.annotations)
                self.ui.statistics:updateBookAnnotationsNumber(book.doc_props,
                    book.doc_settings:readSetting("partial_md5_checksum"), highlights_nb, notes_nb)
            end
        end
    end
    -- save filters: type, style, color, edited text, current chapter
    self.filter_table.enabled_books_nb = nil
    self.filter_table.current_chapter_idx = nil
    self.filter_table.search_string = nil
    self.filter_table.search_case_sensitive = nil
    G_reader_settings:saveSetting("bookmarks_browser_filter", next(self.filter_table) and self.filter_table)
end

function BookmarkBrowser:updateBookmarkList(item_number, item_match)
    local item_table, title, subtitle
    if item_number == nil or item_number == -1 then
        item_table = self:getItemTable()
        title = self.is_single and T(_("Bookmarks: %1"), #item_table)
            or T(_("Books: %1"), self.visible_books_nb) .. SEPARATOR ..
               T(_("Bookmarks: %1"), #item_table - self.visible_books_nb)
        subtitle = self:getBookmarkListSubtitle()
    end
    self.bm_list:switchItemTable(title, item_table, item_number, item_match, subtitle)
end

function BookmarkBrowser:refreshBookmarkList()
    self.bm_list:updateItems(1, true) -- same page of the list
end

function BookmarkBrowser:refreshBookmarkListSubtitle()
    self.bm_list:switchItemTable(nil, nil, -1, nil, self:getBookmarkListSubtitle()) -- same page of the list
end

function BookmarkBrowser:getBookmarkListSubtitle()
    if self.select_count then
        return T(_("Selected: %1"), self.select_count)
    else
        if self.filters_nb > 0 then
            if self.filters_nb > 1 then
                return T(_("Filters: %1"), self.filters_nb)
            else -- single filter
                if self.filter_table.enabled_books_nb < #self.books then
                    return _("Filtered by book")
                elseif self.filter_table.search_string then
                    return T(_("Search query: %1"), self.filter_table.search_string)
                elseif self.filter_table.type then
                    local t = {}
                    if self.filter_table.type["highlight"] then
                        table.insert(t, TYPE_STRING["highlight"])
                    end
                    if self.filter_table.type["note"] then
                        table.insert(t, TYPE_STRING["note"])
                    end
                    if self.filter_table.type["bookmark"] then
                        table.insert(t, TYPE_STRING["bookmark"])
                    end
                    return T(_("Type: %1"), util.stringLower(table.concat(t, ", ")))
                elseif self.filter_table.text_edited then
                    return _("Filtered by edited highlighted text")
                elseif self.filter_table.current_chapter and self.is_single then
                    return _("Filtered by current chapter")
                elseif self.filter_table.style then
                    return self:getFilterStyleColorString("style")
                elseif self.filter_table.color then
                    return self:getFilterStyleColorString("color")
                end
            end
        else -- no filters
            return self.is_single and T(_("Current page: %1"), self.curr_page_string) or ""
        end
    end
end

function BookmarkBrowser:getBookList(files)
    -- builds list of books that have been opened, have doc_props, have annotations
    -- sorted by combined title "Authors • Title"
    local current_file = self.ui.document and self.ui.document.file
    if files then
        self.is_single = nil
    else -- single book: current document
        self.is_single = true
        files = { [current_file] = true }
    end
    local books = {}
    for file in pairs(files) do
        local is_current_file, is_archived, is_deleted, is_locked, doc_path, doc_settings, doc_props, annotations
        local file_ext = file:sub(-3)
        if file_ext == "lua" then -- BookMetadataArchive
            is_archived = true
            doc_settings = DocSettings.openSettingsFile(file) -- cannot flush
            doc_props = doc_settings:readSetting("doc_props")
            annotations = doc_settings:readSetting("annotations")
            doc_path = doc_settings:readSetting("doc_path")
            is_deleted = not lfs.attributes(doc_path)
        else -- document
            is_current_file = current_file == file
            if is_current_file then
                doc_settings = self.ui.doc_settings
                doc_props = self.ui.doc_props
                annotations = self.ui.annotation.annotations
            else
                doc_settings = BookList.hasBookBeenOpened(file) and BookList.getDocSettings(file)
                if doc_settings then
                    doc_props = doc_settings:readSetting("doc_props")
                    annotations = doc_settings:readSetting("annotations")
                    if file_ext == "pdf" then
                        is_locked = doc_settings:readSetting("highlight_write_into_pdf")
                        if is_locked == nil then
                            is_locked = G_reader_settings:readSetting("highlight_write_into_pdf")
                        end
                    end
                end
            end
        end
        if annotations and #annotations > 0 then
            local hl_color_name = doc_settings:readSetting("highlight_color")
            if not is_current_file then
                doc_props = self.ui.bookinfo.extendProps(doc_props, doc_path or file)
            end
            doc_props.has_cover = true -- enable "Book cover" button in the book dialog
            table.insert(books, { -- self.books entry
                enabled         = true, -- start with showing all books from the source
                file            = file,
                doc_path        = doc_path,
                is_current_file = is_current_file,
                is_archived     = is_archived,
                is_deleted      = is_deleted,
                is_locked       = is_locked, -- write highlight into pdf
                doc_settings    = doc_settings,
                doc_props       = doc_props,
                annotations     = annotations,
                hl_color_name   = hl_color_name,
                hl_color        = hl_color_name and ReaderHighlight:getHighlightColor(hl_color_name, nil, true),
                text            = not self.is_single and
                                    util.stringLower((doc_props.authors or "") .. doc_props.display_title), -- for sorting
                -- will be filled when building item table
                item_table_idx  = nil,
                visible_idx     = nil, -- index in visible books list
                bookmarks_nb    = nil, -- filtered
            })
        end
    end
    table.sort(books, BookList.getCollateSortFunc())
    return books
end

function BookmarkBrowser:doesBookmarkMatch(a, a_type)
    if self.filter_table.type and not self.filter_table.type[a_type] then return end
    if self.filter_table.text_edited and not a.text_edited then return end
    if self.filter_table.current_chapter and self.is_single then
        self.filter_table.current_chapter_idx = self.filter_table.current_chapter_idx
            or self.ui.toc:getTocIndexByPage(self.ui:getCurrentPage())
        local a_toc_idx = self.ui.toc:getTocIndexByPage(a.page)
        if self.filter_table.current_chapter_idx and a_toc_idx
            and self.filter_table.current_chapter_idx ~= a_toc_idx then return end
    end
    if self.filter_table.style and not tableMatch(self.filter_table.style, a.drawer) then return end
    if self.filter_table.color and not tableMatch(self.filter_table.color, a.color) then return end
    if self.filter_table.search_string then
        local text = a.text or ""
        if a.note then
            text = text .. "\u{FFFF}" .. a.note
        end
        if util.stringSearch(text, self.filter_table.search_string, self.filter_table.search_case_sensitive) == 0 then
            return
        end
    end
    return true
end

function BookmarkBrowser:getNumberOfFilters()
    return (self.filter_table.enabled_books_nb < #self.books and 1 or 0)
         + (self.filter_table.type and 1 or 0)
         + (self.filter_table.text_edited and 1 or 0)
         + (self.filter_table.current_chapter and self.is_single and 1 or 0)
         + (self.filter_table.style and 1 or 0)
         + (self.filter_table.color and 1 or 0)
         + (self.filter_table.search_string and 1 or 0)
end

function BookmarkBrowser:getItemTable()
    local curr_page_index
    if self.is_single then
        local curr_page_num = self.ui.bookmark:getCurrentPageNumber()
        self.curr_page_string = self.ui.bookmark:getBookmarkPageString(curr_page_num)
        curr_page_index = self.ui.annotation:getInsertionIndex({ page = curr_page_num })
        curr_page_index = self.is_reverse_sorting and #self.ui.annotation.annotations + 1 - curr_page_index or curr_page_index
        self.curr_page_index_filtered = curr_page_index
    end
    self.filters_nb = self:getNumberOfFilters()
    local no_filter = self.filters_nb == 0
    self.visible_books_nb = 0 -- may differ from the enabled books number due to bookmarks filtering
    local item_table = {}
    for self_books_idx, book in ipairs(self.books) do
        if book.enabled then
            local book_item_table_idx = #item_table + 1
            local bookmark_idx = 0
            local annotations_nb = #book.annotations
            local num = annotations_nb + 1
            local book_item_table = {}
            for i = 1, annotations_nb do
                local anno_idx = self.is_reverse_sorting and num - i or i
                local a = book.annotations[anno_idx]
                local a_type = getBookmarkType(a)
                if no_filter or self:doesBookmarkMatch(a, a_type) then
                    bookmark_idx = bookmark_idx + 1
                    local item_color = self:getItemColor(book, a)
                    local item = { -- item_table boookmark entry
                        text             = nil,
                        text_bgcolor     = not self.bookmarks_items_show_color_side_line and item_color or nil,
                        side_line_color  = self.bookmarks_items_show_color_side_line and (item_color or Blitbuffer.COLOR_WHITE),
                        mandatory        = self.is_single and self.ui.bookmark:getBookmarkPageString(a.page)
                                            or a.pageref or a.pageno,
                        mandatory_dim    = nil, -- self.is_single only
                        after_curr_page  = nil, -- self.is_single only
                        datetime         = a.datetime,
                        datetime_updated = a.datetime_updated or a.datetime,
                        text_orig        = a.text or "",
                        chapter          = a.chapter,
                        note             = a.note,
                        drawer           = a.drawer,
                        color            = a.color,
                        type             = a_type,
                        bookmark_idx     = bookmark_idx,
                        book_idx         = book_item_table_idx,
                        anno_idx         = anno_idx,
                    }
                    item.text = self:getItemText(item)
                    if self.is_single then
                        if self.curr_page_string == item.mandatory then -- curent page
                            item.bold = true
                        else
                            if (not self.is_reverse_sorting and i >= curr_page_index)
                                    or (self.is_reverse_sorting and i <= curr_page_index) then -- pages after current
                                item.mandatory_dim = true
                                item.after_curr_page = true
                            end
                        end
                    end
                    table.insert(book_item_table, item)
                elseif self.is_single then
                    self.curr_page_index_filtered = self.curr_page_index_filtered - 1
                end
            end
            local bookmarks_nb = #book_item_table
            book.bookmarks_nb = bookmarks_nb
            if bookmarks_nb > 0 then
                self.visible_books_nb = self.visible_books_nb + 1
                if self.sorting_date_key then -- sort by date
                    self.curr_page_datetime = self.is_single
                        and book_item_table[math.max(1, math.min(self.curr_page_index_filtered, #book_item_table))][self.sorting_date_key]
                    table.sort(book_item_table, self.is_reverse_sorting
                        and function(a, b) return a[self.sorting_date_key] > b[self.sorting_date_key] end
                         or function(a, b) return a[self.sorting_date_key] < b[self.sorting_date_key] end)
                end
                if self.is_single then
                    item_table = book_item_table
                else
                    book.item_table_idx = book_item_table_idx
                    book.visible_idx = self.visible_books_nb
                    local mandatory = "(" .. bookmarks_nb .. ")"
                    if book.is_archived and not book.is_deleted then
                        mandatory = "\u{E28B} " .. mandatory -- 'book open'
                    end
                    table.insert(item_table, { -- item_table book entry
                        text           = self.ui.bookinfo.combineAuthorsTitle(book.doc_props.authors, book.doc_props.display_title),
                        bold           = true,
                        mandatory      = mandatory,
                        self_books_idx = self_books_idx,
                    })
                    table.move(book_item_table, 1, bookmarks_nb, #item_table + 1, item_table)
                end
            end
        end
    end
    return item_table
end

function BookmarkBrowser:getItemText(item)
    local prefix_style = self.bookmarks_items_show_style and item.drawer and STYLE_PREFIX[item.drawer]
    local text
    if item.type == "highlight" or self.items_text == "text" then
        local prefix = prefix_style and (item.note and prefix_style .. TYPE_PREFIX["note"] or prefix_style)
            or self.prefix_type[item.type]
        text = prefix .. item.text_orig
    else
        if item.type == "note" and self.items_text == "note" then
            local prefix = prefix_style and prefix_style .. TYPE_PREFIX["note"]
                or self.prefix_type[item.type]
            text = prefix .. item.note
        else
            if item.type == "bookmark" then
                text = self.prefix_type["bookmark"]
            else -- it is a note, but we show the "highlight" prefix before the highlighted text
                text = prefix_style or self.prefix_type["highlight"]
            end
            if self.items_text == "all" or self.items_text == "note" then
                text = text .. item.text_orig
            end
            if item.note then
                text = text .. EN_SPACE .. TYPE_PREFIX["note"] .. item.note
            end
        end
    end
    if self.sorting_date_key and self.prefix_date then
        local datetime_str = item[self.sorting_date_key]
        return BD.ltr(self.prefix_date_short and datetime_str:sub(1, 10) or datetime_str) .. EN_SPACE .. text
    end
    return text
end

function BookmarkBrowser:getItemColor(book, anno)
    if anno.drawer and self.bookmarks_items_show_color then
        if anno.color == nil then
            return self.bookmarks_items_show_color_default and (book.hl_color or self.hl_color)
        elseif anno.color == book.hl_color_name then
            return self.bookmarks_items_show_color_default and book.hl_color
        elseif anno.color == self.hl_color_name then
            -- always show system default color if book has its default color
            return (self.bookmarks_items_show_color_default or book.hl_color) and self.hl_color
        else
            return ReaderHighlight:getHighlightColor(anno.color, nil, true)
        end
    end
end

function BookmarkBrowser:onMenuSelect(item)
    if self.select_count then
        item.dim = not item.dim or nil
        if item.self_books_idx then -- book, select/deselect all bookmarks
            local count = 0
            local bookmarks_nb = self.books[item.self_books_idx].bookmarks_nb
            for i = item.idx + 1, item.idx + bookmarks_nb do
                if self.bm_list.item_table[i].dim ~= item.dim then
                    self.bm_list.item_table[i].dim = item.dim
                    count = count + 1
                end
            end
            self.select_count = self.select_count + (item.dim and count or -count)
        else -- bookmark
            self.select_count = self.select_count + (item.dim and 1 or -1)
        end
        self:refreshBookmarkListSubtitle()
    else
        if self.is_single then
            self:goToBookmark(item)
        else
            if item.self_books_idx then
                self:showBookDialog(item)
            else
                self:showBookmarkDetails(item)
            end
        end
    end
end

function BookmarkBrowser:onMenuHold(item)
    if self.select_count then
        self:showSelectDialog()
    else
        if self.is_single then
            self:showBookmarkDetails(item)
        else
            self:toggleSelectMode()
            if item.book_idx then -- bookmark
                item.dim = true
                self.select_count = 1
            end
            self:refreshBookmarkListSubtitle()
        end
    end
end

function BookmarkBrowser:toggleSelectMode()
    if self.select_count then
        for _, v in ipairs(self.bm_list.item_table) do
            v.dim = nil
            if v.after_curr_page then
                v.mandatory_dim = true
            end
        end
        self.select_count = nil
        self.bm_list:setTitleBarLeftIcon("appbar.menu")
    else
        self.select_count = 0
        self.bm_list:setTitleBarLeftIcon("check")
    end
    self:refreshBookmarkListSubtitle()
end

function BookmarkBrowser:showSelectDialog()
    local item_table = self.bm_list.item_table
    local bookmarks_nb = self.is_single and #item_table or #item_table - self.visible_books_nb
    local actions_enabled = self.select_count > 0
    local select_dialog
    local function updateList()
        UIManager:close(select_dialog)
        self:toggleSelectMode()
        self:updateBookmarkList(-1)
    end
    local function selectAll(toggle)
        UIManager:close(select_dialog)
        for _, item in ipairs(item_table) do
            item.dim = toggle
        end
        self.select_count = toggle and bookmarks_nb or 0
        self:refreshBookmarkListSubtitle()
    end
    local buttons = {
        {
            {
                text = _("Remove bookmarks"),
                enabled = actions_enabled,
                callback = function()
                    self:removeSelectedBookmarks(updateList)
                end,
            },
            {
                text = _("Style"),
                enabled = actions_enabled,
                callback = function()
                    self:editSelectedBookmarksStyleColor(updateList)
                end,
            },
        },
        {
            {
                text = _("Remove notes"),
                enabled = actions_enabled,
                callback = function()
                    self:removeSelectedBookmarksNotes(updateList)
                end,
            },
            {
                text = _("Color"),
                enabled = actions_enabled,
                callback = function()
                    self:editSelectedBookmarksStyleColor(updateList, true)
                end,
            },
        },
        {}, -- separator
    }
    if self.ui.exporter then
        table.insert(buttons, self:genExportHighlightsButton(function()
                UIManager:close(select_dialog)
                self:toggleSelectMode()
            end))
        table.insert(buttons, {}) -- separator
    end
    table.insert(buttons, {
        {
            text = _("Deselect all"),
            enabled = actions_enabled,
            callback = function()
                selectAll()
            end,
        },
        {
            text = _("Select all"),
            enabled = self.select_count < bookmarks_nb,
            callback = function()
                selectAll(true)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = _("Exit select mode"),
            callback = function()
                UIManager:close(select_dialog)
                self:toggleSelectMode()
            end,
        },
    })
    select_dialog = ButtonDialog:new{
        title = actions_enabled
            and T(N_("1 bookmark selected", "%1 bookmarks selected", self.select_count), self.select_count)
             or _("No bookmarks selected"),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(select_dialog)
end

function BookmarkBrowser:removeSelectedBookmarks(updateList)
    UIManager:show(ConfirmBox:new{
        text = _("Remove bookmarks?"),
        ok_text = _("Remove"),
        ok_callback = function()
            local item_table = self.bm_list.item_table
            local books = {}
            for _, item in ipairs(item_table) do
                if item.dim and item.book_idx then -- bookmark
                    local book = self.is_single and self.books[1]
                        or self.books[item_table[item.book_idx].self_books_idx]
                    books[book] = books[book] or {}
                    table.insert(books[book], item.anno_idx)
                end
            end
            for book, anno_idxs in pairs(books) do
                table.sort(anno_idxs)
                for i = #anno_idxs, 1, -1 do
                    local anno_idx = anno_idxs[i]
                    if book.is_current_file then
                        self.ui.bookmark:removeItem(book.annotations[anno_idx], anno_idx)
                    else
                        table.remove(book.annotations, anno_idx)
                    end
                end
                if not book.is_current_file then
                    self.books_updated[book] = (self.books_updated[book] or 0) + 1
                end
            end
            updateList()
        end,
    })
end

function BookmarkBrowser:removeSelectedBookmarksNotes(updateList)
    UIManager:show(ConfirmBox:new{
        text = _("Remove notes?"),
        ok_text = _("Remove"),
        ok_callback = function()
            local current_book_updated
            for _, item in ipairs(self.bm_list.item_table) do
                if item.dim and item.note then
                    local book, anno = self:getItemBookAndAnnotation(item)
                    anno.note = nil
                    if book.is_current_file then
                        current_book_updated = true
                        self.ui.highlight:writePdfAnnotation("content", anno, "")
                        self.ui:handleEvent(Event:new("AnnotationsModified",
                            { anno, nb_highlights_added = 1, nb_notes_added = -1 }))
                    else
                        self.books_updated[book] = (self.books_updated[book] or 0) + 1
                    end
                end
            end
            if current_book_updated and self.ui.view.highlight.note_mark then -- refresh note marker
                UIManager:setDirty(self.ui.dialog, "ui")
            end
            updateList()
        end,
    })
end

function BookmarkBrowser:editSelectedBookmarksStyleColor(updateList, is_color)
    local mode = is_color and "color" or "drawer"
    UIManager:show(ButtonSelector:new{
        values = is_color and ReaderHighlight:getHighlightColorList() or ReaderHighlight.getHighlightStyles(),
        callback = function(value)
            for _, item in ipairs(self.bm_list.item_table) do
                if item.dim and item.drawer then -- exclude page bookmarks
                    local book, anno = self:getItemBookAndAnnotation(item)
                    anno[mode] = value
                    if book.is_current_file then
                        self.ui.highlight:applyHighlightChanges(anno)
                    else
                        ReaderAnnotation:onAnnotationsModified({ anno }) -- update datetime_updated
                        self.books_updated[book] = self.books_updated[book] or 0
                    end
                end
            end
            updateList()
        end,
    })
end

function BookmarkBrowser:showBookDialog(item)
    local book = self.books[item.self_books_idx]
    local file = book.doc_path or book.file
    local book_dialog
    local function close_dialog_callback()
        UIManager:close(book_dialog)
    end
    local buttons = {
        {
            {
                text = _("Open"),
                enabled = not book.is_archived,
                callback = function()
                    UIManager:close(book_dialog)
                    self.bm_list:onClose()
                    if self.ui.document then
                        if not book.is_current_file then
                            self.ui:switchDocument(file)
                        end
                    else
                        self.ui:openFile(file)
                    end
                end,
            },
            filemanagerutil.genBookInformationButton(book.doc_settings, book.doc_props, close_dialog_callback),
        },
        {
            filemanagerutil.genBookCoverButton(file, book.doc_props, close_dialog_callback, book.is_deleted),
            filemanagerutil.genBookDescriptionButton(file, book.doc_props, close_dialog_callback),
        },
        {}, -- separator
        {
            {
                text = _("Single book"),
                checked_func = function()
                    return self.filter_table.enabled_books_nb == 1
                end,
                no_refresh_checkmark = true,
                callback = function()
                    UIManager:close(book_dialog)
                    local enabled = self.filter_table.enabled_books_nb == 1 or nil
                    for i, book_ in ipairs(self.books) do
                        if i ~= item.self_books_idx then
                            book_.enabled = enabled
                        end
                    end
                    self.filter_table.enabled_books_nb = enabled and #self.books or 1
                    self:updateBookmarkList(nil, { self_books_idx = item.self_books_idx })
                end,
            },
        },
        {
            self:genShowBookListButton(close_dialog_callback),
        },
    }
    book_dialog = ButtonDialog:new{
        title = self.ui.bookinfo.combineAuthorsTitle(book.doc_props.authors, book.doc_props.display_title, true),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(book_dialog)
end

function BookmarkBrowser:getFilterStyleColorString(mode)
    local filter, count = tableValueSize(self.filter_table[mode])
    if mode == "style" then
        if filter then
            return T(_("Style: %1"), ReaderHighlight:getHighlightStyleString(filter))
        elseif count then
            return T(_("Styles: %1"), count)
        end
        return _("Style")
    else -- "color"
        if filter then
            return T(_("Color: %1"), ReaderHighlight:getHighlightColorString(filter))
        elseif count then
            return T(_("Colors: %1"), count)
        end
        return _("Color")
    end
end

function BookmarkBrowser:showBookmarkListMenu()
    local are_disabled_books = self.filter_table.enabled_books_nb < #self.books
    local bm_list_menu
    local function genTypeButton(bm_type)
        return {
            text = TYPE_PREFIX[bm_type] .. TYPE_STRING[bm_type],
            checked_func = function()
                return self.filter_table.type and self.filter_table.type[bm_type]
            end,
            no_refresh_checkmark = true,
            callback = function()
                UIManager:close(bm_list_menu)
                self.filter_table.type = self.filter_table.type or {}
                self.filter_table.type[bm_type] = not self.filter_table.type[bm_type] or nil
                local type_nb = util.tableSize(self.filter_table.type)
                if type_nb == 0 or type_nb == 3 then
                    self.filter_table.type = nil
                end
                self:updateBookmarkList()
            end,
        }
    end
    local function setFilter(mode, value)
        UIManager:close(bm_list_menu)
        self.filter_table[mode] = value
        self:updateBookmarkList()
    end
    local function genColorStyleButton(mode)
        local values = mode == "style" and ReaderHighlight.getHighlightStyles()
                                        or ReaderHighlight:getHighlightColorList()
        return {
            text = self:getFilterStyleColorString(mode),
            callback = function()
                UIManager:show(ButtonSelector:new{
                    current_value = self.filter_table[mode],
                    values = values,
                    multi_choice = select(2, tableValueSize(self.filter_table[mode])),
                    callback = function(value)
                        setFilter(mode, value)
                    end,
                })
            end,
            hold_callback = function()
                if self.filter_table[mode] then
                    setFilter(mode) -- reset
                else
                    UIManager:show(ButtonSelector:new{
                        values = values,
                        multi_choice = true,
                        callback = function(value)
                            setFilter(mode, value)
                        end,
                    })
                end
            end,
        }
    end

    local chapter_or_books_button = self.is_single and
        {
            text = _("Current chapter"),
            checked_func = function()
                return self.filter_table.current_chapter
            end,
            no_refresh_checkmark = true,
            callback = function()
                UIManager:close(bm_list_menu)
                self.filter_table.current_chapter = not self.filter_table.current_chapter or nil
                self:updateBookmarkList()
            end,
        } or
        {
            text = are_disabled_books
                and T(_("Books: %1 / %2"), self.filter_table.enabled_books_nb, #self.books) or _("Books"),
            callback = function()
                UIManager:close(bm_list_menu)
                self:showBookList(true)
            end,
            hold_callback = function()
                if are_disabled_books then
                    UIManager:close(bm_list_menu)
                    for _, book in ipairs(self.books) do
                        book.enabled = true
                    end
                    self.filter_table.enabled_books_nb = #self.books
                    self:updateBookmarkList()
                end
            end,
        }

    local buttons = {
        {
            {
                text = _("Any type"),
                enabled = self.filter_table.type ~= nil,
                checked_func = function()
                    return self.filter_table.type == nil
                end,
                no_refresh_checkmark = true,
                callback = function()
                    UIManager:close(bm_list_menu)
                    self.filter_table.type = nil
                    self:updateBookmarkList()
                end,
            },
            genTypeButton("highlight"),
        },
        {
            genTypeButton("bookmark"),
            genTypeButton("note"),
        },
        {}, -- separator
        {
            {
                text = _("Edited text"),
                checked_func = function()
                    return self.filter_table.text_edited ~= nil
                end,
                no_refresh_checkmark = true,
                callback = function()
                    UIManager:close(bm_list_menu)
                    self.filter_table.text_edited = not self.filter_table.text_edited or nil
                    self:updateBookmarkList()
                end,
            },
            genColorStyleButton("style"),
        },
        {
            chapter_or_books_button,
            genColorStyleButton("color"),
        },
        {}, -- separator
        {
            {
                text = _("Select"),
                callback = function()
                    UIManager:close(bm_list_menu)
                    self:toggleSelectMode()
                end,
            },
            {
                text = self.filter_table.search_string
                    and T(_("Search: %1"), self.filter_table.search_string) or _("Search"),
                callback = function()
                    UIManager:close(bm_list_menu)
                    self:showSearchDialog()
                end,
                hold_callback = function()
                    if self.filter_table.search_string then
                        UIManager:close(bm_list_menu)
                        self.filter_table.search_string = nil
                        self.filter_table.search_case_sensitive = nil
                        self:updateBookmarkList()
                    end
                end,
            },
        },
        {
            {
                text = _("Reset all filters"),
                enabled = self.filters_nb > 0,
                callback = function()
                    UIManager:close(bm_list_menu)
                    if are_disabled_books then
                        for _, book in ipairs(self.books) do
                            book.enabled = true
                        end
                    end
                    self.filter_table = { enabled_books_nb = #self.books }
                    self:updateBookmarkList()
                end,
            },
        },
        {}, -- separator
        {
            {
                text = _("Reverse sorting"),
                checked_func = function()
                    return self.is_reverse_sorting
                end,
                no_refresh_checkmark = true,
                callback = function()
                    UIManager:close(bm_list_menu)
                    self.is_reverse_sorting = not self.is_reverse_sorting or nil
                    G_reader_settings:saveSetting("bookmarks_items_reverse_sorting", self.is_reverse_sorting)
                    self:updateBookmarkList()
                end,
            },
            {
                text = T(_("Sort by: %1"), SORT_STRING[self.sorting_mode]),
                callback = function()
                    UIManager:show(ButtonSelector:new{
                        current_value = self.sorting_mode,
                        values = {
                            { SORT_STRING["page"], "page" },
                            { SORT_STRING["date"], "date" },
                            { SORT_STRING["date_updated"], "date_updated" },
                        },
                        callback = function(value)
                            UIManager:close(bm_list_menu)
                            self.sorting_mode = value
                            self.sorting_date_key = SORT_DATE_KEY[value]
                            G_reader_settings:saveSetting("bookmarks_items_sorting", value ~= "page" and value or nil)
                            self:updateBookmarkList()
                        end,
                    })
                end,
            },
        },
        {}, -- separator
    }
    if self.ui.exporter then
        table.insert(buttons, self:genExportHighlightsButton(function() UIManager:close(bm_list_menu) end))
        if not self.is_single then
            table.insert(buttons, {}) -- separator
        end
    end
    if self.is_single then -- Reader
        table.insert(buttons, {
            {
                text = _("Export annotations for syncing"),
                callback = function()
                    UIManager:close(bm_list_menu)
                    self.ui.annotation:onExportAnnotations()
                end,
            },
        })
        table.insert(buttons, {}) -- separator
        if self.ui.document.is_pdf then
            table.insert(buttons, {
                {
                    text = _("Import embedded annotations"),
                    enabled = self.ui.document.configurable.text_wrap == 0, -- reflow mode off
                    callback = function()
                        UIManager:close(bm_list_menu)
                        self:importEmbeddedAnnotations()
                    end,
                },
            })
            table.insert(buttons, {}) -- separator
        end
        table.insert(buttons, {
            {
                text = _("Current page"),
                callback = function()
                    UIManager:close(bm_list_menu)
                    local idx
                    if self.sorting_date_key then
                        for i, v in ipairs(self.bm_list.item_table) do
                            if v[self.sorting_date_key] == self.curr_page_datetime then
                                idx = i
                                break
                            end
                        end
                    else -- sort by page
                        idx = self.curr_page_index_filtered
                    end
                    self:updateBookmarkList(idx)
                end,
            },
            {
                text = _("Latest bookmark"),
                enabled = self.filters_nb == 0,
                callback = function()
                    UIManager:close(bm_list_menu)
                    local idx
                    if self.sorting_date_key then
                        idx = self.is_reverse_sorting and 1 or #self.bm_list.item_table
                    else -- sort by page
                        idx = select(2, self.ui.bookmark:getLatestBookmark())
                        idx = self.is_reverse_sorting and #self.bm_list.item_table - idx + 1 or idx
                    end
                    self:updateBookmarkList(idx)
                    self:showBookmarkDetails(self.bm_list.item_table[idx])
                end,
            },
        })
    else -- bookmark browser
        table.insert(buttons, {
            self:genShowBookListButton(function() UIManager:close(bm_list_menu) end),
        })
        table.insert(buttons, {
            {
                text = T(_("Book source: %1"), SOURCE_STRING[self.source_key]),
                callback = function()
                    UIManager:close(bm_list_menu)
                    self:showSourceDialog(true)
                end,
            },
        })
    end
    bm_list_menu = ButtonDialog:new{
        title = _("Filters"),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(bm_list_menu)
end

function BookmarkBrowser:showSearchDialog(search_string)
    local filter_table = self.filter_table or {}
    local search_dialog, check_button_case
    search_dialog = InputDialog:new{
        title = _("Enter text to search for"),
        input = search_string or filter_table.search_string,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(search_dialog)
                    end,
                },
                {
                    text = _("Search"),
                    callback = function()
                        local str = search_dialog:getInputText()
                        if str ~= "" then
                            UIManager:close(search_dialog)
                            filter_table.search_string = str
                            filter_table.search_case_sensitive = check_button_case.checked
                            if self.bm_list then
                                self:updateBookmarkList()
                            else -- from ReaderMenu
                                self:show(nil, filter_table)
                            end
                        end
                    end,
                },
            },
        },
    }
    check_button_case = CheckButton:new{
        text = _("Case sensitive"),
        checked = filter_table.search_case_sensitive,
        parent = search_dialog,
    }
    search_dialog:addWidget(check_button_case)
    UIManager:show(search_dialog)
    search_dialog:onShowKeyboard()
end

function BookmarkBrowser:genExportHighlightsButton(caller_callback)
    return {{
        text = _("Export highlights and notes"),
        enabled = self.ui.exporter:isReady(),
        callback = function()
            self:exportHighlights()
            caller_callback()
        end,
    }}
end

function BookmarkBrowser:exportHighlights()
    local function genBookKey(book_arg)
        return {
            file         = book_arg.file,
            doc_path     = book_arg.doc_path,
            doc_settings = book_arg.doc_settings,
            doc_props    = book_arg.doc_props,
        }
    end
    local book, books, book_annotations
    if self.is_single then
        book = self.books[1]
        local book_key = genBookKey(book)
        books = { [book_key] = {} }
        book_annotations = books[book_key]
    else
        books = {}
    end
    for _, item in ipairs(self.bm_list.item_table) do
        if item.self_books_idx then -- book
            book = self.books[item.self_books_idx]
            local book_key = genBookKey(book)
            books[book_key] = {}
            book_annotations = books[book_key]
        else -- bookmark
            if not self.select_count or item.dim then
                table.insert(book_annotations, book.annotations[item.anno_idx])
            end
        end
    end
    self.ui.exporter:exportBooksNotes(books)
end

function BookmarkBrowser:importEmbeddedAnnotations()
    -- for book.is_single only
    local annotations = self.ui.document:getEmbeddedAnnotations()
    if annotations then
        local count, skipped = self.ui.highlight:importEmbeddedAnnotations(annotations)
        if count > 0 then
            self:updateBookmarkList(-1)
            local msg = T(N_("1 annotation imported.", "%1 annotations imported.", count), count)
            if skipped > 0 then
                msg = msg .. "\n" .. T(N_("1 duplicate skipped.", "%1 duplicates skipped.", skipped), skipped)
            end
            UIManager:show(InfoMessage:new{ text = msg })
        else
            UIManager:show(InfoMessage:new{ text = _("All embedded annotations are already imported.") })
        end
    else
        UIManager:show(InfoMessage:new{ text = _("No embedded annotations found.") })
    end
end

-- book list

function BookmarkBrowser:genShowBookListButton(caller_callback)
    return {
        text = _("Book list"),
        enabled = self.visible_books_nb > 0,
        callback = function()
            caller_callback()
            self:showBookList()
        end,
    }
end

function BookmarkBrowser:showBookList(multi_choice)
    local book_list, subtitle, onMenuSelect, title_bar_left_icon, onLeftButtonTap
    local function getSubTitle(books_nb)
        return T(_("Enabled books: %1"), books_nb)
    end
    local function updateBookList(books_nb)
        book_list.title_bar:setSubTitle(getSubTitle(books_nb), true)
        book_list:updateItems(1, true)
    end
    local item_table = {}
    if multi_choice then -- to enable/disable books
        subtitle = getSubTitle(self.filter_table.enabled_books_nb)
        local books_enabled = { books_nb = self.filter_table.enabled_books_nb }
        for i, book in ipairs(self.books) do
            books_enabled[i] = book.enabled
            item_table[i] = {
                text = self.ui.bookinfo.combineAuthorsTitle(book.doc_props.authors, book.doc_props.display_title),
                bold = book.is_current_file,
                file = book.doc_path or book.file,
                mandatory = book.enabled and CHECKMARK,
            }
        end
        onMenuSelect = function(self_menu, item) -- toggle book selection
            self.books_filter_table = {} -- manual selection, reset all filters
            local idx = item.idx
            books_enabled[idx] = not books_enabled[idx] or nil
            books_enabled.books_nb = books_enabled.books_nb + (books_enabled[idx] and 1 or -1)
            item_table[idx].mandatory = books_enabled[idx] and CHECKMARK
            updateBookList(books_enabled.books_nb)
        end
        title_bar_left_icon = "check"
        onLeftButtonTap = function()
            self:showBookListMenu(book_list, books_enabled)
        end
    else -- to jump to a book in bookmark list
        for _, book in ipairs(self.books) do
            if book.enabled and book.bookmarks_nb > 0 then
                local item = self.bm_list.item_table[book.item_table_idx]
                table.insert(item_table, {
                    text = item.text,
                    bold = book.is_current_file,
                    file = book.doc_path or book.file,
                    mandatory = item.mandatory,
                    item_table_idx = book.item_table_idx,
                })
            end
        end
        onMenuSelect = function(self_menu, item) -- jump to a book
            UIManager:close(book_list)
            self:updateBookmarkList(item.item_table_idx)
        end
    end

    book_list = BookList:new{
        title = T(_("Books: %1"), #item_table),
        subtitle = subtitle,
        item_table = item_table,
        title_bar_left_icon = title_bar_left_icon,
        onLeftButtonTap = onLeftButtonTap,
        onMenuSelect = onMenuSelect,
        onMenuHold = function(self_menu, item)
            UIManager:show(InfoMessage:new{ text = item.file, show_icon = false })
        end,
        updateBookList = updateBookList,
    }
    UIManager:show(book_list)
end

function BookmarkBrowser:showBookListMenu(book_list, books_enabled)
    local empty_prop = "\u{0000}" .. _("N/A") -- sorted first
    local book_list_menu
    local function updateBookList(match_func)
        local count = 0
        for i, item in ipairs(book_list.item_table) do
            if match_func(i) then
                count = count + 1
                books_enabled[i] = true
                item.mandatory = CHECKMARK
            else
                books_enabled[i] = nil
                item.mandatory = nil
            end
        end
        books_enabled.books_nb = count
        book_list.updateBookList(count)
    end
    local function genStatusButton(status)
        return {
            text = BookList.getBookStatusString(status),
            enabled = self.source_key ~= "metadata_archive",
            checked_func = function()
                return self.books_filter_table.status and self.books_filter_table.status[status]
            end,
            no_refresh_checkmark = true,
            callback = function()
                UIManager:close(book_list_menu)
                self.books_filter_table.status = self.books_filter_table.status or {}
                self.books_filter_table.status[status] = not self.books_filter_table.status[status] or nil
                local status_nb = util.tableSize(self.books_filter_table.status)
                if status_nb == 0 or status_nb == #BookList.getBookStatuses() then
                    self.books_filter_table.status = nil
                end
                updateBookList(function(i)
                    return not self.books_filter_table.status
                            or self.books_filter_table.status[BookList.getBookStatus(self.books[i].file)]
                end)
            end,
        }
    end
    local function genMetadataButton(button_text, button_prop)
        return {
            text = button_text,
            callback = function()
                UIManager:close(book_list_menu)
                local prop_values = {}
                for idx, book in ipairs(self.books) do
                    local doc_prop = book.doc_props[button_prop]
                    if doc_prop == nil then
                        doc_prop = { empty_prop }
                    elseif button_prop == "series" then
                        doc_prop = { doc_prop }
                    elseif button_prop == "language" then
                        doc_prop = { doc_prop:lower() }
                    else -- "authors", "keywords"
                        doc_prop = util.splitToArray(doc_prop, "\n")
                    end
                    for _, prop in ipairs(doc_prop) do
                        prop_values[prop] = prop_values[prop] or {}
                        prop_values[prop][idx] = true
                    end
                end
                self:showPropValueList(button_prop, prop_values,
                    function(item_idxs)
                        updateBookList(function(i)
                            return item_idxs[i] and
                                (not self.books_filter_table.status
                                  or self.books_filter_table.status[BookList.getBookStatus(self.books[i].file)])
                        end)
                    end
                )
            end,
        }
    end

    local buttons = {
        {
            {
                text = _("Any status"),
                enabled = self.books_filter_table.status ~= nil,
                checked_func = function()
                    return self.books_filter_table.status == nil
                end,
                no_refresh_checkmark = true,
                callback = function()
                    UIManager:close(book_list_menu)
                    self.books_filter_table.status = nil
                    updateBookList(function(i)
                        return not self.books_filter_table.status
                                or self.books_filter_table.status[BookList.getBookStatus(self.books[i].file)]
                    end)
                end,
            },
        },
        {
            genStatusButton("reading"),
            genStatusButton("abandoned"),
        },
        {
            genStatusButton("complete"),
            genStatusButton("dnf"),
        },
        {}, -- separator
        {
            genMetadataButton(_("Author(s)"), "authors"),
            genMetadataButton(_("Series"), "series"),
        },
        {
            genMetadataButton(_("Language"), "language"),
            genMetadataButton(_("Keywords"), "keywords"),
        },
        {}, -- separator
        {
            {
                text = _("Deselect all"),
                callback = function()
                    UIManager:close(book_list_menu)
                    self.books_filter_table = {}
                    updateBookList(function(i) return false end)
                end,
            },
            {
                text = _("Select all"),
                callback = function()
                    UIManager:close(book_list_menu)
                    self.books_filter_table = {}
                    updateBookList(function(i) return true end)
                end,
            },
        },
        {}, -- separator
        {
            {
                text = _("Apply"),
                callback = function()
                    UIManager:close(book_list_menu)
                    UIManager:close(book_list)
                    local do_update
                    for i, book in ipairs(self.books) do
                        if book.enabled ~= books_enabled[i] then
                            book.enabled = books_enabled[i]
                            do_update = true
                        end
                    end
                    if do_update then
                        self.filter_table.enabled_books_nb = books_enabled.books_nb
                        self:updateBookmarkList()
                    end
                end,
            },
        },
    }
    book_list_menu = ButtonDialog:new{
        title = _("Filters"),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(book_list_menu)
end

function BookmarkBrowser:showPropValueList(prop, prop_values, caller_callback)
    local prop_list
    local prop_item_table = {}
    for value, item_idxs in pairs(prop_values) do
        table.insert(prop_item_table, {
            text = value,
            mandatory = util.tableSize(item_idxs),
            callback = function()
                UIManager:close(prop_list)
                caller_callback(item_idxs)
                self.books_filter_table = {}
            end,
        })
    end
    table.sort(prop_item_table, BookList.getCollateSortFunc())
    prop_list = BookList:new{
        title = T(_("%1: %2"), self.ui.bookinfo.prop_text[prop]:sub(1, -2), #prop_item_table),
        item_table = prop_item_table,
    }
    UIManager:show(prop_list)
end

-- bookmark details

function BookmarkBrowser:getItemBookAndAnnotation(item)
    local book = self.is_single and self.books[1] or self.books[self.bm_list.item_table[item.book_idx].self_books_idx]
    return book, book.annotations[item.anno_idx]
end

function BookmarkBrowser:showBookmarkDetails(item_or_index)
    local item, item_table, book, anno
    if self.bm_list then -- from bookmark list
        item = item_or_index
        item_table = self.bm_list.item_table
        book, anno = self:getItemBookAndAnnotation(item)
    else -- from highlight popup dialog
        self.books = self.books or self:getBookList()
        book = self.books[1]
        item_table = book.annotations
        book.bookmarks_nb = #item_table
        anno = item_table[item_or_index]
        item = {
            mandatory        = self.ui.bookmark:getBookmarkPageString(anno.page),
            datetime         = anno.datetime,
            datetime_updated = anno.datetime_updated or anno.datetime,
            text_orig        = anno.text or "",
            chapter          = anno.chapter,
            note             = anno.note,
            drawer           = anno.drawer,
            color            = anno.color,
            type             = getBookmarkType(anno),
            bookmark_idx     = item_or_index,
            anno_idx         = item_or_index,
            idx              = item_or_index,
        }
    end
    local items_nb = #item_table
    local first_bookmark_idx = self.is_single and 1 or 2

    local textviewer
    local function _showBookmarkDetails(idx)
        textviewer:onClose()
        if self.bm_list then
            self:updateBookmarkList(idx)
            self:showBookmarkDetails(item_table[idx])
        else
            self:showBookmarkDetails(idx)
        end
    end
    local function _showPrevBookmarkDetails()
        if item.idx > first_bookmark_idx then
            local idx = item.idx - 1
            if item_table[idx].self_books_idx then -- book
                idx = idx - 1
            end
            _showBookmarkDetails(idx)
        end
    end
    local function _showNextBookmarkDetails()
        if item.idx < items_nb then
            local idx = item.idx + 1
            if item_table[idx].self_books_idx then -- book
                idx = idx + 1
            end
            _showBookmarkDetails(idx)
        end
    end

    local label_prev, label_next, label_first, label_last = BD.getArrowLabels()
    local title, buttons_table
    if self.is_single then -- bookmark list
        title = T(_("Bookmark: %1 / %2"), item.idx, book.bookmarks_nb)
        buttons_table = {{
            {
                text = label_first,
                enabled = item.idx > first_bookmark_idx,
                callback = function()
                    _showBookmarkDetails(first_bookmark_idx)
                end,
            },
            {
                text = label_prev,
                enabled = item.idx > first_bookmark_idx,
                callback = _showPrevBookmarkDetails,
            },
            {
                text = label_next,
                enabled = item.idx < items_nb,
                callback = _showNextBookmarkDetails,
            },
            {
                text = label_last,
                enabled = item.idx < items_nb,
                callback = function()
                    _showBookmarkDetails(items_nb)
                end,
            },
        }}
    else -- bookmark browser
        title = T(_("Book: %1 / %2"), book.visible_idx, self.visible_books_nb) .. SEPARATOR ..
                T(_("Bookmark: %1 / %2"), item.idx - book.item_table_idx, book.bookmarks_nb)
        buttons_table = {{
            {
                text = label_first,
                enabled = item.idx > first_bookmark_idx,
                callback = function() --  -- first bookmark of the previous book
                    _showBookmarkDetails(item.book_idx == 1 and 2 or self.bm_list.item_table[item.book_idx - 1].book_idx + 1)
                end,
                hold_callback = function() -- first bookmark of the first book
                    _showBookmarkDetails(first_bookmark_idx)
                end,
            },
            {
                text = label_prev,
                enabled = item.idx > first_bookmark_idx,
                callback = _showPrevBookmarkDetails, -- previous bookmark
                hold_callback = function() -- first bookmark of the book
                    _showBookmarkDetails(book.item_table_idx + 1)
                end,
            },
            {
                text = label_next,
                enabled = item.idx < items_nb,
                callback = _showNextBookmarkDetails, -- next bookmark
                hold_callback = function() -- last bookmark of the book
                    _showBookmarkDetails(book.item_table_idx + book.bookmarks_nb)
                end,
            },
            {
                text = label_last,
                enabled = book.visible_idx < self.visible_books_nb,
                callback = function() --  -- first bookmark of the next book
                    _showBookmarkDetails(book.item_table_idx + book.bookmarks_nb + 2)
                end,
                hold_callback = function() -- first bookmark of the last book
                    _showBookmarkDetails(self.bm_list.item_table[items_nb].book_idx + 1)
                end,
            },
        }}
    end
    table.insert(buttons_table, {
        {
            text = "\u{F48E}", -- 'bin'
            enabled = not book.is_locked,
            callback = function()
                self:removeBookmark(item, textviewer)
            end,
        },
        {
            text = _("Style"),
            enabled = not book.is_locked and anno.drawer ~= nil,
            callback = function()
                self:editBookmarkStyleColor(item, textviewer)
            end,
        },
        {
            text = _("Color"),
            enabled = not book.is_locked and anno.drawer ~= nil,
            callback = function()
                self:editBookmarkStyleColor(item, textviewer, true)
            end,
        },
        {
            text = _("Note"),
            enabled = not book.is_locked,
            callback = function()
                self:editBookmarkNote(item, textviewer)
            end,
        },
    })
    if self.is_single then
        table.insert(buttons_table, {
            {
                text = _("Reset text"),
                enabled = anno.text_edited ~= nil,
                callback = function()
                    self:setHighlightedText(item, textviewer)
                end,
            },
            {
                text = _("Edit text"),
                callback = function()
                    self:editHighlightedText(item, textviewer)
                end,
            },
        })
    end
    table.insert(buttons_table, {
        {
            text = self.is_single and _("Go to bookmark") or _("View in book"),
            enabled = not book.is_archived,
            callback = function()
                textviewer:onClose()
                self:goToBookmark(item)
            end,
        },
        {
            text = _("Close"),
            callback = function()
                textviewer:onClose()
            end,
        },
    })

    textviewer = TextViewer:new{
        title = title,
        text = self:getBookmarkDetailsText(item, book),
        text_type = "bookmark",
        buttons_table = buttons_table,
        page_turn_callback_prev = _showPrevBookmarkDetails,
        page_turn_callback_next = _showNextBookmarkDetails,
    }
    UIManager:show(textviewer)
end

function BookmarkBrowser:getDialogHeader(item, full)
    return table.concat({
        BD.ltr(item[self.sorting_date_key or "datetime"]),
        T(_("Page %1"), item.mandatory),
        full and item.drawer and ReaderHighlight:getHighlightStyleString(item.drawer),
        full and item.color and ReaderHighlight:getHighlightColorString(item.color),
    }, SEPARATOR)
end

function BookmarkBrowser:getBookmarkDetailsText(item, book)
    local text_prefix = item.type == "bookmark" and TYPE_PREFIX["bookmark"] or TYPE_PREFIX["highlight"]
    local t = {
        T(_("%1: %2"), makeBold(_("Chapter")), item.chapter or ""),
        "",
        self:getDialogHeader(item, true),
        "",
        text_prefix .. (item.text_orig or item.text),
        "",
        item.note and TYPE_PREFIX["note"] .. item.note,
    }
    if not self.is_single then
        table.insert(t, 1,
            T(_("%1: %2"), makeBold(_("Title")), book.doc_props.display_title))
        table.insert(t, 2,
            T(_("%1: %2"), makeBold(_("Author(s)")),
                self.ui.bookinfo.prettifyAuthors(book.doc_props.authors, 1)))
    end
    return TextBoxWidget.PTF_HEADER .. table.concat(t, "\n")
end

function BookmarkBrowser:editBookmarkStyleColor(item, textviewer, is_color)
    local book, anno = self:getItemBookAndAnnotation(item)
    local mode = is_color and "color" or "drawer"
    UIManager:show(ButtonSelector:new{
        current_value = anno[mode],
        values = is_color and ReaderHighlight:getHighlightColorList() or ReaderHighlight.getHighlightStyles(),
        callback = function(value)
            anno[mode] = value
            -- book
            if book.is_current_file then
                self.ui.highlight:applyHighlightChanges(anno)
            else
                ReaderAnnotation:onAnnotationsModified({ anno }) -- update datetime_updated
                self.books_updated[book] = self.books_updated[book] or 0
            end
            -- bookmark browser
            textviewer:onClose()
            if self.bm_list then
                if self.filter_table[is_color and "color" or "style"] or self.sorting_mode == "date_updated" then
                    self:updateBookmarkList(-1)
                else
                    item[mode] = value
                    if is_color then
                        if self.bookmarks_items_show_color then
                            if self.bookmarks_items_show_color_side_line then
                                item.side_line_color = self:getItemColor(book, anno) or Blitbuffer.COLOR_WHITE
                            else
                                item.text_bgcolor = self:getItemColor(book, anno)
                            end
                            self:refreshBookmarkList()
                        end
                    else
                        if self.bookmarks_items_show_style then
                            item.text = self:getItemText(item)
                            self:refreshBookmarkList()
                        end
                    end
                    self:showBookmarkDetails(item)
                end
            else
                item[mode] = value
                self:showBookmarkDetails(item.idx)
            end
        end,
    })
end

function BookmarkBrowser:removeBookmark(item, textviewer)
    UIManager:show(ConfirmBox:new{
        text = _("Remove this bookmark?"),
        ok_text = _("Remove"),
        ok_callback = function()
            -- book
            local book, anno = self:getItemBookAndAnnotation(item)
            if book.is_current_file then
                self.ui.bookmark:removeItem(anno, item.anno_idx)
            else
                table.remove(book.annotations, item.anno_idx)
                self.books_updated[book] = (self.books_updated[book] or 0) + 1
            end
            -- bookmark browser
--            textviewer:onClose()
UIManager:close(textviewer)
            if self.bm_list then
                self:updateBookmarkList(-1)
            end
        end,
    })
end

function BookmarkBrowser:editBookmarkNote(item_or_index, textviewer, is_new_note, new_note)
    local item, book, anno
    if textviewer then -- from bookmark details
        item = item_or_index
        book, anno = self:getItemBookAndAnnotation(item)
    else -- from highlight popup dialog
        self.books = self:getBookList()
        book = self.books[1]
        anno = book.annotations[item_or_index]
        item = {
            mandatory        = self.ui.bookmark:getBookmarkPageString(anno.page),
            datetime         = anno.datetime,
            datetime_updated = anno.datetime_updated or anno.datetime,
            note             = anno.note,
            type             = getBookmarkType(anno),
        }
    end
    local input_text = item.note
    if new_note then
        if input_text then
            input_text = input_text .. "\n\n" .. new_note
        else
            input_text = new_note
        end
    end
    local input_dialog
    input_dialog = InputDialog:new{
        title = _("Edit note"),
        description = "   " .. self:getDialogHeader(item),
        input = input_text,
        allow_newline = true,
        add_scroll_buttons = true,
        use_available_height = true,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(input_dialog)
                        if is_new_note then
                            -- "Add note" called from highlight dialog and cancelled, remove saved highlight
                            self.ui.bookmark:removeItemByIndex(item_or_index)
                        end
                    end,
                },
                {
                    text = _("Paste"), -- insert highlighted text
                    enabled = anno.text ~= nil,
                    callback = function()
                        input_dialog:addTextToInput(anno.text)
                    end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local value = input_dialog:getInputText()
                        value = value ~= "" and value or nil -- blank input deletes note
                        UIManager:close(input_dialog)
                        anno.note = value
                        local new_type = getBookmarkType(anno)
                        local type_changed = item.type ~= new_type
                        -- book
                        local datetime_updated
                        if book.is_current_file then
                            if item.type ~= "bookmark" then
                                self.ui.highlight:writePdfAnnotation("content", anno, value or "")
                                if type_changed then
                                    if item.type == "highlight" then
                                        self.ui:handleEvent(Event:new("AnnotationsModified",
                                            { anno, nb_highlights_added = -1, nb_notes_added = 1 }))
                                    else -- "note"
                                        self.ui:handleEvent(Event:new("AnnotationsModified",
                                            { anno, nb_highlights_added = 1, nb_notes_added = -1 }))
                                    end
                                    if self.ui.view.highlight.note_mark then -- refresh note marker
                                        UIManager:setDirty(self.ui.dialog, "ui")
                                    end
                                    datetime_updated = true
                                end
                            end
                        else
                            self.books_updated[book] = (self.books_updated[book] or 0) + (type_changed and 1 or 0)
                        end
                        if not datetime_updated then
                            ReaderAnnotation:onAnnotationsModified({ anno }) -- update datetime_updated
                        end
                        -- bookmark browser
                        if textviewer then
                            textviewer:onClose()
                            if self.bm_list then
                                if (self.filter_table.type and type_changed) or self.sorting_mode == "date_updated" then
                                    self:updateBookmarkList(-1)
                                else
                                    item.type = new_type
                                    item.note = anno.note
                                    item.text = self:getItemText(item)
                                    self:refreshBookmarkList()
                                    self:showBookmarkDetails(item)
                                end
                            else
                                item.type = new_type
                                item.note = anno.note
                                self:showBookmarkDetails(item.idx)
                            end
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(input_dialog)
    input_dialog:onShowKeyboard()
end

function BookmarkBrowser:setHighlightedText(item, textviewer, text)
    -- for book.is_single only
    local anno = self.ui.annotation.annotations[item.anno_idx]
    local text_edited_prev = anno.text_edited
    if text then
        anno.text_edited = true
    else -- reset to selected text
        anno.text_edited = nil
        if anno.drawer then
            if self.ui.rolling then
                text = self.ui.document:getTextFromXPointers(anno.pos0, anno.pos1)
            else
                text = self.ui.document:getTextFromPositions(anno.pos0, anno.pos1).text
            end
        else -- page bookmark
            local chapter = self.ui.toc:getTocTitleByPage(anno.page)
            text = chapter and chapter ~= "" and T(_("in %1"), chapter) or nil
        end
    end
    anno.text = text
    -- book
    ReaderAnnotation:onAnnotationsModified({ anno }) -- update datetime_updated
    -- bookmark browser
    textviewer:onClose()
    if self.bm_list then
        if self.filter_table.text_edited and anno.text_edited ~= text_edited_prev then
            self:updateBookmarkList(-1)
        else
            item.text_orig = text
            item.text = self:getItemText(item)
            self:refreshBookmarkList()
            self:showBookmarkDetails(item)
        end
    else
        item.text_orig = text
        self:showBookmarkDetails(item.idx)
    end
end

function BookmarkBrowser:editHighlightedText(item, textviewer)
    -- for book.is_single only
    local input_dialog
    input_dialog = InputDialog:new{
        title = _("Edit text"),
        description = "   " .. self:getDialogHeader(item),
        input = item.text_orig,
        allow_newline = true,
        add_scroll_buttons = true,
        use_available_height = true,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(input_dialog)
                    end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        self:setHighlightedText(item, textviewer, input_dialog:getInputText())
                        UIManager:close(input_dialog)
                    end,
                },
            },
        },
    }
    UIManager:show(input_dialog)
    input_dialog:onShowKeyboard()
end

function BookmarkBrowser:goToBookmark(item)
    local book, anno = self:getItemBookAndAnnotation(item)
    if self.bm_list then
        self.bm_list:onClose()
    end
    local after_open_callback = function(ui)
        ui.link:addCurrentLocationToStack()
        ui.bookmark:gotoBookmark(anno.page, anno.pos0)
    end
    if self.ui.document then
        if book.is_current_file then
            after_open_callback(self.ui)
        else
            self.ui:switchDocument(book.file, nil, after_open_callback)
        end
    else
        self.ui:openFile(book.file, nil, nil, nil, after_open_callback)
    end
end

return BookmarkBrowser
