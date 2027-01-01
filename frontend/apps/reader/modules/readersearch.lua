local BD = require("ui/bidi")
local ButtonDialog = require("ui/widget/buttondialog")
local CheckButton = require("ui/widget/checkbutton")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local Notification = require("ui/widget/notification")
local SpinWidget = require("ui/widget/spinwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local Utf8Proc = require("ffi/utf8proc")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local C_ = _.pgettext
local Screen = Device.screen
local T = require("ffi/util").template

local icon_size = Screen:scaleBySize(0.8 * G_defaults:readSetting("DGENERIC_ICON_SIZE")) -- square icons

local ReaderSearch = InputContainer:extend{
    direction = 0, -- 0 for search forward, 1 for search backward
    case_insensitive = true, -- default to case insensitive
    whole_words = false,
    whole_words_flags = 0x1000,

    -- For CreDocuments, different search features are available:
    -- Enhanced search flags:
    --   MATCH_ACROSS_TEXT_NODES     = 0x0001
    --   COLLAPSE_CONSECUTIVE_SPACES = 0x0002
    --   NORMALIZE_CANONICAL         = 0x0004
    --   NORMALIZE_COMPATIBILITY     = 0x0008
    --   IGNORE_FORMAT_CONTROL_CHARS = 0x0010
    --   FOLD_SPACES                 = 0x0020
    --   FOLD_APOSTROPHES            = 0x0040
    --   FOLD_HYPHENS                = 0x0080
    --   IGNORE_DIACRITICS           = 0x0100
    --   MATCH_WHOLE_WORDS           = 0x1000
    -- Make a few types of search available as (mutually exclusive) check buttons
    -- (These are available to be updated/extended by user-patches)
    search_types = {
        { text = _("Ignore diacritics and accents"), flags = 0x01FF, regex = false },
        -- { text = _("As typed"), flags = 0x0017, regex = false },
        -- { text = _("Legacy search"), flags = 0x0000, regex = false },
        { text = _("Regular expression (long-press for help)"), flags = 0x0001, regex = true },
    },
    default_search_type = { flags = 0x00FF, regex = false }, -- Most except IGNORE_DIACRITICS and MATCH_WHOLE_WORDS

    -- For a regex like [a-z\. ] many many hits are found, maybe the number of chars on a few pages.
    -- We don't try to catch them all as this is a reader and not a computer science playground. ;)
    -- So if some regex gets more than max_hits a notification will be shown.
    -- Increasing max_hits will slow down search for nasty regex. There is no slowdown for friendly
    -- regexs like `Max|Moritz` for `One|Two|Three`
    -- The speed of the search depends on the regexs. Complex ones might need some time, easy ones
    -- go with the speed of light.
    -- Setting max_hits higher, does not mean to require more memory. More hits means smaller single hits.
    max_hits = 2048, -- maximum hits for findText search; timinges tested on a Tolino
    findall_max_hits = 5000, -- maximum hits for findAllText search

    -- internal: whether we expect results on previous pages
    -- (can be different from self.direction, if, from a page in the
    -- middle of a book, we search forward from start of book)
    _expect_back_results = false,
}

function ReaderSearch:init()
     -- number of words before and after the search string in All search results
    self.findall_nb_context_words = G_reader_settings:readSetting("fulltext_search_nb_context_words") or 5
    self.findall_results_per_page = G_reader_settings:readSetting("fulltext_search_results_per_page") or 10
    self.findall_results_max_lines = G_reader_settings:readSetting("fulltext_search_results_max_lines")
    local search_type = G_reader_settings:readSetting("fulltext_search_type")
    if search_type then
        self.current_search_type = self.ui.paging and self.default_search_type or {
            flags = search_type.flags,
            regex = search_type.regex,
        }
        self.whole_words = search_type.whole_words
        self.case_insensitive = search_type.case_insensitive
    else
        self.current_search_type = self.default_search_type
    end

    self.ui.menu:registerToMainMenu(self)
    self.mirrored_ui = BD.mirroredUILayout()
end

local regex_help_text = _([[
Regular expressions allow you to search for a matching pattern in a text. The simplest pattern is a simple sequence of characters, such as `James Bond`. There are many different varieties of regular expressions, but we support the ECMAScript syntax. The basics will be explained below.

If you want to search for all occurrences of 'Mister Moore', 'Sir Moore' or 'Alfons Moore' but not for 'Lady Moore'.
Enter 'Mister Moore|Sir Moore|Alfons Moore'.

If your search contains a special character from ^$.*+?()[]{}|\/ you have to put a \ before that character.

Examples:
Words containing 'os' -> '[^ ]+os[^ ]+'
Any single character '.' -> 'r.nge'
Any characters '.*' -> 'J.*s'
Numbers -> '[0-9]+'
Character range -> '[a-f]'
Not a space -> '[^ ]'
A word -> '[^ ]*[^ ]'
Last word in a sentence -> '[^ ]*\.'

Complex expressions may lead to an extremely long search time, in which case not all matches will be shown.]])

local SRELL_ERROR_CODES = {}
SRELL_ERROR_CODES[102] = _("Wrong escape '\\'")
SRELL_ERROR_CODES[103] = _("Back reference does not exist.")
SRELL_ERROR_CODES[104] = _("Mismatching brackets '[]'")
SRELL_ERROR_CODES[105] = _("Mismatched parens '()'")
SRELL_ERROR_CODES[106] = _("Mismatched brace '{}'")
SRELL_ERROR_CODES[107] = _("Invalid Range in '{}'")
SRELL_ERROR_CODES[108] = _("Invalid character range")
SRELL_ERROR_CODES[110] = _("No preceding expression in repetition.")
SRELL_ERROR_CODES[111] = _("Expression too complex, some hits will not be shown.")
SRELL_ERROR_CODES[666] = _("Expression may lead to an extremely long search time.")

-- function ReaderSearch:registerKeyEvents()
--     handled by hotkeys.koplugin:
--     if Device:hasKeyboard() then
--         onShowFulltextSearchInputBlank = { { "Alt", "Shift", "S" }, { "Ctrl", "Shift", "S" } }
--     end
-- end

function ReaderSearch:addToMainMenu(menu_items)
    menu_items.fulltext_search_settings = {
        text = _("Fulltext search settings"),
        sub_item_table = {
            {
                text = _("Show all results on text selection"),
                help_text = _("When invoked after text selection, show a list with all results instead of highlighting matches in book pages."),
                checked_func = function()
                    return G_reader_settings:isTrue("fulltext_search_find_all")
                end,
                callback = function()
                    G_reader_settings:flipNilOrFalse("fulltext_search_find_all")
                end,
            },
            {
                text_func = function()
                    return T(_("Words in context: %1"), self.findall_nb_context_words)
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local widget = SpinWidget:new{
                        title_text =  _("Words in context"),
                        value = self.findall_nb_context_words,
                        value_min = 1,
                        value_max = 50,
                        default_value = 5,
                        value_hold_step = 5,
                        callback = function(spin)
                            self.last_search_hash = nil
                            self.findall_nb_context_words = spin.value
                            G_reader_settings:saveSetting("fulltext_search_nb_context_words", spin.value)
                            touchmenu_instance:updateItems()
                        end,
                    }
                    UIManager:show(widget)
                end,
            },
            {
                text_func = function()
                    return T(_("Max lines per result: %1"), self.findall_results_max_lines or _("disabled"))
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local default_value = 4
                    local widget = SpinWidget:new{
                        title_text = _("Max lines per result"),
                        info_text = _("Set maximum number of lines to enable flexible item heights."),
                        value = self.findall_results_max_lines or default_value,
                        value_min = 1,
                        value_max = 10,
                        default_value = default_value,
                        ok_always_enabled = true,
                        callback = function(spin)
                            G_reader_settings:saveSetting("fulltext_search_results_max_lines", spin.value)
                            self.findall_results_max_lines = spin.value
                            self.last_search_hash = nil
                            touchmenu_instance:updateItems()
                        end,
                        extra_text = _("Disable"),
                        extra_callback = function()
                            G_reader_settings:delSetting("fulltext_search_results_max_lines")
                            self.findall_results_max_lines = nil
                            self.last_search_hash = nil
                            touchmenu_instance:updateItems()
                        end,
                    }
                    UIManager:show(widget)
                end,
            },
            {
                text_func = function()
                    local curr_perpage = self.findall_results_max_lines and _("flexible") or self.findall_results_per_page
                    return T(_("Results per page: %1"), curr_perpage)
                end,
                enabled_func = function()
                    return not self.findall_results_max_lines
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local widget = SpinWidget:new{
                        title_text =  _("Results per page"),
                        value = self.findall_results_per_page,
                        value_min = 2,
                        value_max = 24,
                        default_value = 10,
                        callback = function(spin)
                            self.findall_results_per_page = spin.value
                            G_reader_settings:saveSetting("fulltext_search_results_per_page", spin.value)
                            touchmenu_instance:updateItems()
                        end,
                    }
                    UIManager:show(widget)
                end,
                separator = true,
            },
            {
                text = _("Zoom fixed layout documents to full page"),
                help_text = _("On searching, temporarily zoom the document to full page."),
                checked_func = function()
                    return G_reader_settings:isTrue("fulltext_search_zoom_to_page")
                end,
                callback = function()
                    G_reader_settings:flipNilOrFalse("fulltext_search_zoom_to_page")
                end,
            },
        },
    }
    menu_items.fulltext_search = {
        text = _("Fulltext search"),
        callback = function()
            self:onShowFulltextSearchInput()
        end,
    }
    menu_items.fulltext_search_findall_results = {
        text = _("Last fulltext search results"),
        callback = function()
            self:onShowFindAllResults()
        end,
    }
end

function ReaderSearch:searchText(text) -- from highlight dialog
    if G_reader_settings:isTrue("fulltext_search_find_all") then
        self.ui.highlight:clear()
        self:searchCallback(nil, text)
    else
        self:searchCallback(0, text) -- forward
    end
end

function ReaderSearch:searchCallback(reverse, text)
    -- reverse == 1 search backwards; 0 - forward; nil - all results
    -- text is provided when called from the highlight popup dialog
    local search_text = text or self.input_dialog:getInputText()
    if search_text == nil or search_text == "" then return end
    self.ui.doc_settings:saveSetting("fulltext_search_last_search_text", search_text)
    self.last_search_text = search_text
    self.start_page = self.ui.paging and self.view.state.page or self.ui.document:getXPointer()
    if not text then -- from input dialog
        -- search_text comes from our keyboard, and may contain multiple diacritics ordered
        -- in any order: we'd rather have them normalized, and expect the book content to
        -- be proper and normalized text.
        search_text = Utf8Proc.normalize_NFC(search_text)
        self.case_insensitive = not self.check_button_case.checked
        -- self.current_search_type is used as it is (from previous search, or updated by the buttons)
    end
    local use_regex = self.current_search_type.regex
    local regex_error = use_regex and self.ui.document:checkRegex(search_text)
    if use_regex and regex_error ~= 0 then
        logger.dbg("ReaderSearch: regex error", regex_error, SRELL_ERROR_CODES[regex_error])
        local error_message
        if SRELL_ERROR_CODES[regex_error] then
            error_message = T(_("Invalid regular expression:\n%1"), SRELL_ERROR_CODES[regex_error])
        else
            error_message = _("Invalid regular expression.")
        end
        UIManager:show(InfoMessage:new{ text = error_message })
    else
        UIManager:close(self.input_dialog)
        if self.current_search_type.flags == ReaderSearch.default_search_type.flags
            and self.current_search_type.regex == ReaderSearch.default_search_type.regex
            and self.whole_words == ReaderSearch.whole_words
            and self.case_insensitive == ReaderSearch.case_insensitive
        then -- default
            G_reader_settings:delSetting("fulltext_search_type")
        else
            G_reader_settings:saveSetting("fulltext_search_type", {
                    flags = self.current_search_type.flags,
                    regex = self.current_search_type.regex,
                    whole_words = self.whole_words,
                    case_insensitive = self.case_insensitive,
                })
        end
        if reverse then -- provided as 0 or 1
            self.last_search_hash = nil
            self:onShowSearchDialog(search_text, reverse, self.current_search_type, self.case_insensitive)
        else
            local Trapper = require("ui/trapper")
            Trapper:wrap(function()
                self:findAllText(search_text)
            end)
        end
    end
end

function ReaderSearch:onShowFulltextSearchInput(search_string)
    local backward_text, forward_text = BD.getArrowLabels()
    self.input_dialog = InputDialog:new{
        title = _("Enter text to search for"),
        width = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 0.9),
        input = search_string or self.last_search_text or self.ui.doc_settings:readSetting("fulltext_search_last_search_text"),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(self.input_dialog)
                    end,
                },
                {
                    -- @translators Find all results in entire document, button displayed on the search bar, should be short.
                    text = C_("Search text", "All"),
                    callback = function()
                        self:searchCallback()
                    end,
                },
                {
                    text = backward_text,
                    callback = function()
                        self:searchCallback(1)
                    end,
                },
                {
                    text = forward_text,
                    is_enter_default = true,
                    callback = function()
                        self:searchCallback(0)
                    end,
                },
            },
        },
    }

    self.check_button_case = CheckButton:new{
        text = _("Case sensitive"),
        checked = not self.case_insensitive,
        parent = self.input_dialog,
    }
    self.input_dialog:addWidget(self.check_button_case)

    local whole_words_button = CheckButton:new{
        text = _("Whole words"),
        checked = self.whole_words,
        callback = function()
            self.whole_words = not self.whole_words
        end,
        parent = self.input_dialog,
    }
    self.input_dialog:addWidget(whole_words_button)

    if self.ui.rolling then
        -- Add mutually exclusive check buttons, to select one of our search types
        -- (or none and use our default_search_type)
        local search_type_buttons = {}
        local search_type_buttons_refresh = function()
            for _, button in ipairs(search_type_buttons) do
                button.checked = button.checked_func()
                button:enable() -- this updates its state
            end
        end

        whole_words_button.checked_func = function()
            return self.whole_words
        end
        whole_words_button.callback = function()
            self.whole_words = not self.whole_words
            if self.current_search_type.regex then
                self.current_search_type = self.default_search_type
            end
            search_type_buttons_refresh()
        end
        table.insert(search_type_buttons, whole_words_button)

        for _, search_type in ipairs(self.search_types) do
            local button = CheckButton:new{
                text = search_type.text,
                checked_func = function()
                    return self.current_search_type.flags == search_type.flags
                        and self.current_search_type.regex == search_type.regex
                end,
                callback = function()
                    -- Our buttons are mutually exclusive, but we can have
                    -- none of them checked
                    if self.current_search_type.flags == search_type.flags
                            and self.current_search_type.regex == search_type.regex then
                        -- All unchecked: back to default search type
                        self.current_search_type = self.default_search_type
                    else
                        self.current_search_type = search_type
                    end
                    if self.current_search_type.regex then
                        self.whole_words = false
                    end
                    search_type_buttons_refresh()
                end,
                hold_callback = search_type.regex and function()
                    UIManager:show(InfoMessage:new{
                        text = regex_help_text,
                        width = math.floor(Screen:getWidth() * 0.9),
                    })
                end,
                parent = self.input_dialog,
            }
            button.checked = button.checked_func()
            table.insert(search_type_buttons, button)
            self.input_dialog:addWidget(button)
        end
        search_type_buttons_refresh() -- update all buttons states
    end

    UIManager:show(self.input_dialog)
    self.input_dialog:onShowKeyboard()
end

function ReaderSearch:onShowSearchDialog(text, direction, search_type, case_insensitive)
    local zoom_to_page = G_reader_settings:isTrue("fulltext_search_zoom_to_page")
    local neglect_current_location = false
    local current_page

    local do_search = function(search_func, search_term, param)
        return function()
            if self.ui.paging and zoom_to_page and not self.skim_mode then
                self.skim_mode = true
                self.ui.paging:enterSkimMode() -- "page" view
            end
            local no_results = true -- for notification
            local res, cancelled = search_func(self, search_term, param, search_type, case_insensitive)
            if cancelled then
                return true
            end
            if res then
                if self.ui.paging then
                    if not current_page then -- initial search
                        current_page = self.ui.paging.current_page
                    end
                    no_results = false
                    self.ui.link:onGotoLink({page = res.page - 1}, neglect_current_location, nil, true) -- no notification
                    self.view.highlight.temp[res.page] = res
                else
                    -- Was previously just:
                    --   self.ui.link:onGotoLink(res[1].start, neglect_current_location)

                    -- To avoid problems with edge cases, crengine may now give us links
                    -- that are on previous/next page of the page we should show. And
                    -- sometimes even xpointers that resolve to no page.
                    -- We need to loop thru all the results until we find one suitable,
                    -- to follow its link and go to the next/prev page with occurrences.
                    local valid_link, hit_direction
                    -- If backward search, results are already in a reversed order, so we'll
                    -- start from the nearest to current page one.
                    for _, r in ipairs(res) do
                        -- result's start and end may be on different pages, we must
                        -- consider both
                        local r_start = r["start"]
                        local r_end = r["end"]
                        local r_start_page = self.ui.document:getPageFromXPointer(r_start)
                        local r_end_page = self.ui.document:getPageFromXPointer(r_end)
                        logger.dbg("res.start page & xpointer:", r_start_page, r_start)
                        logger.dbg("res.end page & xpointer:", r_end_page, r_end)
                        local bounds = {}
                        if self._expect_back_results then
                            -- Process end of occurrence first, which is nearest to current page
                            table.insert(bounds, {r_end, r_end_page, 1})
                            table.insert(bounds, {r_start, r_start_page, 0})
                        else
                            table.insert(bounds, {r_start, r_start_page, 0})
                            table.insert(bounds, {r_end, r_end_page, 1})
                        end
                        for _, b in ipairs(bounds) do
                            local xpointer = b[1]
                            local page = b[2]
                            -- Look if it is valid for us
                            if page then -- it should resolve to a page
                                if not current_page then -- initial search
                                    -- We can (and should if there are) display results on current page
                                    current_page = self.ui.document:getCurrentPage()
                                    if (self._expect_back_results and page <= current_page) or
                                       (not self._expect_back_results and page >= current_page) then
                                        valid_link = xpointer
                                    end
                                else -- subsequent searches
                                    -- We must change page, so only consider results from
                                    -- another page, in the adequate search direction
                                    current_page = self.ui.document:getCurrentPage()
                                    if (self._expect_back_results and page < current_page) or
                                       (not self._expect_back_results and page > current_page) then
                                        valid_link = xpointer
                                    end
                                end
                            end
                            if valid_link then
                                hit_direction = b[3]
                                break
                            end
                        end
                        if valid_link then
                            break
                        end
                    end
                    if valid_link then
                        no_results = false
                        self.ui.link:onGotoLink({xpointer=valid_link}, neglect_current_location)
                        -- crengine highlights the hits as a side effect of findText, which was
                        -- lost with the subprocess: redo it, from this page where we know there's
                        -- one. Search from the page edge on the side of the hit we know is on it.
                        self:findText(search_term, 0, hit_direction, search_type, case_insensitive)
                    end
                end
                if not neglect_current_location then
                    -- Initial search: onGotoLink() has added the current page to the location stack,
                    -- and we don't want this to be done when showing further pages with results.
                    -- But if this initial search is showing results on the current page, we don't want
                    -- the original page added: we will do it when we jump to a different page.
                    -- For now, only do this with CreDocument. With PDF, whether in single page mode or
                    -- in scroll mode, the view can scroll a bit when showing results, and we want to
                    -- allow "go back" to restore the original viewport.
                    if self.ui.rolling and self.view.view_mode == "page" then
                        if current_page == self.ui.document:getCurrentPage() then
                            self.ui.link:popFromLocationStack()
                            neglect_current_location = false
                        else
                            -- We won't add further result pages to the location stack ("Go back").
                            neglect_current_location = true
                        end
                    end
                end
            end
            if no_results then
                if self.skim_mode then
                    self.skim_mode = nil
                    self.ui.paging:exitSkimMode()
                end
                UIManager:show(Notification:new{
                    text = self._expect_back_results and _("No results on preceding pages")
                                                      or _("No results on following pages"),
                })
            end
        end
    end
    local Trapper = require("ui/trapper")
    local function search(func, pattern, param)
        return function()
            Trapper:wrap(do_search(func, pattern, param))
        end
    end
    local _mirrored_ui = self.mirrored_ui
    local invert_buttons = self.ui.view:shouldInvertBiDiLayoutMirroring()
    local backward_text, forward_text, from_start_text, from_end_text = BD.getArrowLabels()
    -- We can't use BD.invert() as we are not fullscreen and it would re-invert other
    -- Reader features like footer. So, we need to re-order all the things ourselves.
    if invert_buttons then
        backward_text, forward_text = forward_text, backward_text
        from_start_text, from_end_text = from_end_text, from_start_text
        _mirrored_ui = not _mirrored_ui
    end
    local has_keys, has_modifier, modifier, direction_left, direction_right
    if Device:hasKeys() then
        has_keys = true
        has_modifier = Device:hasScreenKB() or Device:hasKeyboard()
        modifier = Device:hasScreenKB() and "ScreenKB" or "Shift"
        direction_left = _mirrored_ui and "Right" or "Left"
        direction_right = _mirrored_ui and "Left" or "Right"
    end
    local buttons = {
        {
            text = from_start_text,
            vsync = true,
            key_bindings = has_modifier and { modifier, { "LPgBack", "RPgBack" } } or nil,
            callback = search(self.searchFromStart, text, nil),
        },
        {
            text = backward_text,
            vsync = true,
            key_bindings = has_modifier and { modifier, direction_left } or nil,
            callback = function()
                if self.ui.rolling or zoom_to_page or not self.ui.paging:onGotoViewRel(-1, true) then
                    search(self.searchNext, text, 1)()
                end
            end,
        },
        {
            text = "-1",
            font_bold = false,
            vsync = true,
            key_bindings = has_keys and { { "LPgBack", "RPgBack" } } or nil,
            callback = function()
                (self.ui.rolling or self.ui.paging):onGotoViewRel(-1)
            end,
        },
        {
            text = "\u{21BA}", -- Anticlockwise Open Circle Arrow
            key_bindings = has_modifier and { modifier, "Back" } or nil,
            callback = function()
                self.search_dialog:onClose()
                self:onGoToStartPage()
                self.ui.link:popFromLocationStack()
            end,
        },
        {
            icon = "appbar.search",
            icon_width = icon_size,
            icon_height = icon_size,
            key_bindings = has_keys and { { "ScreenKBPress", "AA" } } or nil,
            callback = function()
                self.search_dialog:onClose()
                self:onShowFulltextSearchInput()
            end,
        },
        {
            text = "+1",
            font_bold = false,
            vsync = true,
            key_bindings = has_keys and { { "LPgFwd", "RPgFwd" } } or nil,
            callback = function()
                (self.ui.rolling or self.ui.paging):onGotoViewRel(1)
            end,
        },
        {
            text = forward_text,
            vsync = true,
            key_bindings = has_modifier and { modifier, direction_right } or nil,
            callback = function()
                if self.ui.rolling or zoom_to_page or not self.ui.paging:onGotoViewRel(1, true) then
                    search(self.searchNext, text, 0)()
                end
            end,
        },
        {
            text = from_end_text,
            vsync = true,
            key_bindings = has_modifier and { modifier, { "LPgFwd", "RPgFwd" } } or nil,
            callback = search(self.searchFromEnd, text, nil),
        },
    }
    if invert_buttons then
        util.arrayReverse(buttons)
    end
    self.search_dialog = ButtonDialog:new{
        -- alpha = 0.7,
        buttons = { buttons },
        tap_close_callback = function()
            self:restorePageView()
        end,
    }
    Trapper:wrap(function()
        local cancelled = do_search(self.searchFromCurrent, text, direction)()
        if cancelled then
            self:restorePageView()
            return
        end
        UIManager:show(self.search_dialog)
        --- @todo regional
        UIManager:setDirty(self.dialog, "partial")
    end)

    return true
end

-- if case == true or nil, the search is case insensitive
function ReaderSearch:findText(pattern, origin, direction, search_type, case_insensitive)
    local page = self.view.state.page
    if case_insensitive == nil then
        case_insensitive = true
    end
    -- (search_type should be provided all along this module, but
    -- unit tests don't: fallback for them to legacy search)
    local search_flags = search_type and search_type.flags or 0x0000
    if self.whole_words then
        if self.ui.rolling then
            search_flags = search_flags + self.whole_words_flags
        else
            pattern = " " .. pattern .. " "
        end
    end
    local regex = search_type and search_type.regex or false
    local retval, words_found = self.ui.document:findText(pattern, origin, direction, case_insensitive, page, regex, self.max_hits, search_flags)
    return { retval = retval, words_found = words_found, regex = regex,
             regex_error = regex and self.ui.document:getAndClearRegexSearchError() }
end

-- Returns the hits, or nil and true if the user cancelled the search
function ReaderSearch:search(pattern, origin, search_type, case_insensitive)
    logger.dbg("search pattern", pattern)
    local function find_text()
        return self:findText(pattern, origin, self.direction, search_type, case_insensitive)
    end
    local result
    local Trapper = require("ui/trapper")
    if Trapper:isWrapped() then -- as done by the search buttons
        local TrapWidget = require("ui/widget/trapwidget")
        -- No text yet: it stays invisible for a moment, so fast searches don't flash it
        local info = TrapWidget:new{}
        local function show_message()
            info.text = _("Searching… (tap to cancel)")
            info.invisible = nil
            info:init()
            info:onShow()
        end
        local dismissed
        -- Swallow a double tap or key press made before the message can be seen
        info._dismissAndResend = function(this, ...)
            if this.invisible then return true end
            dismissed = true
            return TrapWidget._dismissAndResend(this, ...)
        end
        -- But don't ignore a Close event, sent to all widgets on quit
        info.onClose = function(this)
            dismissed = true
            return TrapWidget._dismissAndResend(this)
        end
        UIManager:show(info)
        UIManager:scheduleIn(0.5, show_message)
        local completed, res = Trapper:dismissableRunInSubprocess(find_text, info)
        UIManager:unschedule(show_message)
        if not completed and dismissed then
            -- We are called from the TrapWidget, which closes itself when we return
            return nil, true
        end
        UIManager:close(info)
        result = res
    end
    if not result then -- synchronous search, or the subprocess failed
        Device:setIgnoreInput(true)
        result = find_text()
        Device:setIgnoreInput(false)
    end
    self:showErrorNotification(result.words_found, result.regex, self.max_hits, result.regex_error)
    return result.retval
end

function ReaderSearch:showErrorNotification(words_found, regex, max_hits, regex_retval)
    regex = regex or self.current_search_type.regex
    max_hits = max_hits or self.findall_max_hits
    regex_retval = regex and (regex_retval or self.ui.document:getAndClearRegexSearchError())
    if regex and regex_retval ~= 0 then
        local error_message
        if SRELL_ERROR_CODES[regex_retval] then
            error_message = SRELL_ERROR_CODES[regex_retval]
        else
            error_message = _("Unspecified error")
        end
        UIManager:show(Notification:new{
            text = error_message,
            timeout = false,
        })
    elseif words_found and words_found >= max_hits then
        UIManager:show(Notification:new{
            text =_("Too many hits"),
            timeout = 4,
         })
    end
end

function ReaderSearch:searchFromStart(pattern, _, search_type, case_insensitive)
    self.direction = 0
    self._expect_back_results = true
    return self:search(pattern, -1, search_type, case_insensitive)
end

function ReaderSearch:searchFromEnd(pattern, _, search_type, case_insensitive)
    self.direction = 1
    self._expect_back_results = false
    return self:search(pattern, -1, search_type, case_insensitive)
end

function ReaderSearch:searchFromCurrent(pattern, direction, search_type, case_insensitive)
    self.direction = direction
    self._expect_back_results = direction == 1
    return self:search(pattern, 0, search_type, case_insensitive)
end

-- ignore current page and search next occurrence
function ReaderSearch:searchNext(pattern, direction, search_type, case_insensitive)
    self.direction = direction
    self._expect_back_results = direction == 1
    return self:search(pattern, 1, search_type, case_insensitive)
end

function ReaderSearch:findAllText(search_text)
    local search_flags = self.current_search_type.flags
    if self.whole_words then
        if self.ui.rolling then
            search_flags = search_flags + self.whole_words_flags
        else
            search_text = " " .. search_text .. " "
        end
    end
    local use_regex = self.current_search_type.regex
    local last_search_hash = (self.last_search_text or "") .. tostring(self.case_insensitive) ..
        tostring(self.whole_words) .. tostring(search_flags) .. tostring(use_regex)
    local not_cached = self.last_search_hash ~= last_search_hash
    if not_cached then
        local Trapper = require("ui/trapper")
        local info = InfoMessage:new{ text = _("Searching… (tap to cancel)") }
        UIManager:show(info)
        UIManager:forceRePaint()
        local completed, res = Trapper:dismissableRunInSubprocess(function()
            return self.ui.document:findAllText(search_text,
                self.case_insensitive, self.findall_nb_context_words, self.findall_max_hits, use_regex, search_flags)
        end, info)
        if not completed then return end
        UIManager:close(info)
        self.last_search_hash = last_search_hash
        self.findall_results = res
        self.findall_results_item_index = nil
    end
    if self.findall_results then
        self:onShowFindAllResults(not_cached)
    else
        UIManager:show(InfoMessage:new{ text = _("No results in the document") })
    end
end

function ReaderSearch:onShowFindAllResults(not_cached)
    if not self.last_search_hash or (not not_cached and self.findall_results == nil) then
        -- no cached results, show input dialog
        self:onShowFulltextSearchInput()
        return
    end

    if not_cached then
        for _, item in ipairs(self.findall_results) do
            local text = { TextBoxWidget.PTF_HEADER } -- use Poor Text Formatting provided by TextBoxWidget
            if item.prev_text then
                table.insert(text, item.prev_text) -- append context before the word
                if not item.prev_text:find("%s$") then -- separate prev context
                    table.insert(text, " ")
                end
            end
            table.insert(text, TextBoxWidget.PTF_BOLD_START) -- start of the word in bold
            -- PDF/Kopt shows full words when only some part matches; let's do the same with CRE
            table.insert(text, item.matched_word_prefix)
            table.insert(text, item.matched_text)
            table.insert(text, item.matched_word_suffix)
            table.insert(text, TextBoxWidget.PTF_BOLD_END) -- end of the word in bold
            if item.next_text then
                if not item.next_text:find("^[%s%p]") then -- separate next context
                    table.insert(text, " ")
                end
                table.insert(text, item.next_text) -- append context after the word
            end
            item.text = table.concat(text)

            local pageno = self.ui.rolling and self.ui.document:getPageFromXPointer(item.start) or item.start
            item.mandatory = self.ui.annotation:getPageRef(item.start, pageno) or pageno
            item.mandatory_dim_func = function()
                return pageno > self.ui:getCurrentPage()
            end
        end
    end

    local invert_layout = self.ui.view:shouldInvertBiDiLayoutMirroring()
    if invert_layout then
        BD.invert()
    end

    self.result_menu = Menu:new{
        subtitle = T(_("Query: %1"), self.last_search_text),
        item_table = self.findall_results,
        items_per_page = self.findall_results_per_page,
        items_max_lines = self.findall_results_max_lines,
        multilines_forced = true, -- to always have search_string in bold
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        title_bar_left_icon = "appbar.menu",
        onLeftButtonTap = function() self:showAllResultsMenuDialog() end,
        onMenuChoice = function(_menu_self, item)
            self:gotoResultsItem(item.idx, true) -- save current location
        end,
        onMenuHold = function(_menu_self, item)
            local text = T(_("Page: %1"), item.mandatory) .. "\n"
            local chapters = self.ui.toc:getFullTocTitleByPage(item.start)
            local last = "• " .. (table.remove(chapters) or "")
            local indent = ""
            if next(chapters) ~= nil then
                for _, level in ipairs(chapters) do
                    text = text .. indent .. "▾ " .. level .. "\n"
                    indent = indent .. " "
                end
            end
            UIManager:show(InfoMessage:new{ text = text .. indent .. last })
            return true
        end,
        close_callback = function()
            self.findall_results_item_index = self.result_menu:getFirstVisibleItemIndex() -- save page number to reopen
            UIManager:close(self.result_menu)
            if invert_layout then
                BD.resetInvert()
            end
        end,
    }
    self:updateAllResultsMenu(nil, self.findall_results_item_index)
    UIManager:show(self.result_menu)
    self:showErrorNotification(#self.findall_results)
end

function ReaderSearch:updateAllResultsMenu(item_table, item_index)
    local items_nb = item_table and #item_table or #self.result_menu.item_table
    local title = T(_("Search results (%1)"), items_nb)
    self.result_menu:switchItemTable(title, item_table, item_index)
end

function ReaderSearch:showAllResultsMenuDialog()
    local item_table = self.result_menu.item_table
    local button_dialog
    local buttons = {
        {
            {
                text = _("All results"),
                callback = function()
                    UIManager:close(button_dialog)
                    self:updateAllResultsMenu(self.findall_results)
                end,
            },
        },
        {
            {
                text = _("Results in current chapter"),
                callback = function()
                    UIManager:close(button_dialog)
                    local current_chapter = self.ui.toc:getTocTitleOfCurrentPage()
                    local new_item_table = {}
                    local chapter_started
                    for _, item in ipairs(item_table) do
                        local item_chapter = self.ui.toc:getTocTitleByPage(item.start)
                        if item_chapter == current_chapter then
                            table.insert(new_item_table, item)
                            chapter_started = true
                        elseif chapter_started then -- chapter ended
                            break
                        end
                    end
                    self:updateAllResultsMenu(new_item_table)
                end,
            },
        },
        {}, -- separator
        {
            {
                text_func = function()
                    local pn = self.ui:getCurrentPage()
                    local pn_or_xp = self.ui.rolling and self.ui.rolling:getLastProgress() or pn
                    return T(_("Current page: %1"), self.ui.annotation:getPageRef(pn_or_xp, pn) or pn)
                end,
                callback = function()
                    UIManager:close(button_dialog)
                    local current_page = self.ui:getCurrentPage()
                    local index
                    for i = 1, #item_table do
                        local item = item_table[i]
                        local item_page = self.ui.rolling and self.ui.document:getPageFromXPointer(item.start) or item.start
                        if item_page == current_page then
                            index = i
                            break
                        elseif item_page > current_page then -- no search results in current page
                            index = i - 1
                            break
                        end
                    end
                    self:updateAllResultsMenu(nil, index or #item_table)
                end,
            },
        },
        {
            {
                text_func = function()
                    local pn = self.ui.rolling and self.ui.document:getPageFromXPointer(self.start_page) or self.start_page
                    return T(_("Go back to original page: %1"), self.ui.annotation:getPageRef(self.start_page, pn) or pn)
                end,
                callback = function()
                    UIManager:close(button_dialog)
                    self.result_menu.close_callback()
                    self:onGoToStartPage()
                end,
            },
        },
    }
    button_dialog = ButtonDialog:new{
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(button_dialog)
end

function ReaderSearch:gotoResultsItem(start_index, save_current_location)
    local current_index = start_index
    local max_items = #self.result_menu.item_table
    local max_pages = self.ui.document:getPageCount()

    -- Decoupled navigation logic
    local function navigateTo(save_loc)
        local item = self.result_menu.item_table[current_index]
        if self.ui.rolling then
            if save_loc then
                self.ui.link:addCurrentLocationToStack()
            end
            self.ui.rolling:onGotoXPointer(item.start)
            self.ui.document:getTextFromXPointers(item.start, item["end"], true) -- highlight
        else
            if not self.skim_mode then
                self.skim_mode = true
                self.ui.paging:enterSkimMode() -- "page" view
            end
            local page = item.start
            local boxes = {}
            for i, box in ipairs(item.boxes) do
                boxes[i] = self.ui.document:nativeToPageRectTransform(page, box)
            end
            self.ui.link:onGotoLink({ page = page - 1 }, not save_loc, nil, true) -- no notification
            self.view.highlight.temp[page] = boxes
        end
        UIManager:setDirty(nil, "ui")
    end
    navigateTo(save_current_location)

    local chevron_left, chevron_right = "chevron.left", "chevron.right"
    local _mirrored_ui = self.mirrored_ui
    local invert_buttons = self.ui.view:shouldInvertBiDiLayoutMirroring()
    if invert_buttons then
        _mirrored_ui = not _mirrored_ui
    end
    if _mirrored_ui then
        chevron_left, chevron_right = chevron_right, chevron_left
    end

    local dialog, result_counter_button
    local function updateInPlace(new_index)
        current_index = new_index
        navigateTo()
        result_counter_button:refresh()
        if dialog.refocusWidget then
            -- will draw focus on NT only
            dialog:refocusWidget(dialog.RENDER_IN_NEXT_TICK)
        end
    end

    local has_keys, has_modifier, modifier, direction_left, direction_right
    if Device:hasKeys() then
        has_keys = true
        has_modifier = Device:hasScreenKB() or Device:hasKeyboard()
        modifier = Device:hasScreenKB() and "ScreenKB" or "Shift"
        direction_left = _mirrored_ui and "Right" or "Left"
        direction_right = _mirrored_ui and "Left" or "Right"
    end
    local button_row = {
        {
            text = "\u{21BA}", -- Anticlockwise Open Circle Arrow
            key_bindings = has_modifier and { modifier, "Back" } or nil,
            callback = function()
                dialog:onClose()
                self:onGoToStartPage()
                self.ui.link:popFromLocationStack()
            end,
        },
        {
            text = "-1",
            font_bold = false,
            enabled_func = function()
                return self.ui:getCurrentPage() > 1
            end,
            key_bindings = has_keys and { { "LPgBack", "RPgBack" } } or nil,
            callback = function()
                (self.ui.rolling or self.ui.paging):onGotoViewRel(-1)
            end,
        },
        {
            icon = chevron_left,
            icon_width = icon_size,
            icon_height = icon_size,
            enabled_func = function()
                return current_index > 1
            end,
            key_bindings = has_modifier and { modifier, direction_left } or nil,
            callback = function()
                updateInPlace(current_index - 1)
            end,
            hold_callback = function()
                updateInPlace(1)
            end,
        },
        {
            id = "result_counter",
            text_func = function()
                return T(_("%1 / %2"), current_index, max_items)
            end,
            font_bold = false,
            width = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 0.25),
            callback = function()
                dialog:onClose()
                self.findall_results_item_index = current_index
                self:onShowFindAllResults()
            end,
        },
        {
            icon = chevron_right,
            icon_width = icon_size,
            icon_height = icon_size,
            enabled_func = function()
                return current_index < max_items
            end,
            key_bindings = has_keys and { modifier, direction_right } or nil,
            callback = function()
                updateInPlace(current_index + 1)
            end,
            hold_callback = function()
                updateInPlace(max_items)
            end,
        },
        {
            text = "+1",
            font_bold = false,
            enabled_func = function()
                return self.ui:getCurrentPage() < max_pages
            end,
            key_bindings = has_keys and { { "LPgFwd", "RPgFwd" } } or nil,
            callback = function()
                (self.ui.rolling or self.ui.paging):onGotoViewRel(1)
            end,
        },
        {
            icon = "appbar.search",
            icon_width = icon_size,
            icon_height = icon_size,
            key_bindings = has_modifier and { { "ScreenKBPress", "AA" } } or nil,
            callback = function()
                dialog:onClose()
                self:onShowFulltextSearchInput()
            end,
        },
    }
    -- Row Layout is already reversed when self.mirrored_ui is true.
    -- We can't use BD.invert() as we are not fullscreen and it would re-invert other
    -- Reader features like footer. So, we need to re-order all the things ourselves.
    if invert_buttons then
        util.arrayReverse(button_row)
    end

    dialog = ButtonDialog:new{
        buttons = { button_row },
        tap_close_callback = function()
            self:restorePageView()
        end,
    }
    UIManager:show(dialog)
    result_counter_button = dialog:getButtonById("result_counter") -- to refresh
end

function ReaderSearch:onGoToStartPage()
    if self.start_page then
        if self.ui.rolling then
            self.ui.rolling:onGotoXPointer(self.start_page)
        else
            self.ui.paging:onGotoPage(self.start_page)
        end
    end
end

function ReaderSearch:restorePageView()
    logger.dbg("highlight clear")
    self.ui.highlight:clear()
    if self.skim_mode then
        self.skim_mode = nil
        self.ui.paging:exitSkimMode()
    end
    UIManager:setDirty(self.dialog, "ui")
end

return ReaderSearch
