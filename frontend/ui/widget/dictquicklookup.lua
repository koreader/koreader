--[[--
This module renders the dictionary widget.

## Dictionary button extension API (for plugins)

Plugins can extend dictionary popup buttons via:

`ReaderDictionary:addToDictButtons(spec)`

Specs are consumed in two places:
1. ReaderDictionary customize menu generation.
2. DictQuickLookup runtime button pool + layout assembly.

There is one unified spec model for both persistent and transient actions.

### Registration lifecycle

- Register once (typically in plugin init) when `self.ui.dictionary` exists.
- Specs are stored by id; ids must be unique.
- Popup instances are created later; callbacks run per popup instance.

### Spec fields

Required:
- `id` (string): unique key used in config/layout/button lookup.

Labels:
- `menu_text` (string): entry label in "Customize buttons" selector (non-conditional only).
- `text` (string): static runtime button label.
- `text_func` (function(dict_popup) -> string): dynamic runtime label.

Visibility and enabled state:
- `show_func` (function(dict_popup) -> bool): runtime visibility gate (default true).
- `enabled` (bool): static enabled state.
- `enable_func` (function(dict_popup) -> bool): dynamic enabled state (takes precedence over `enabled`).

Actions:
- `callback` (function(dict_popup)): tap action.
- `hold_callback` (function(dict_popup)): long-press action.

Layout and style:
- `conditional` (bool): runtime-only transient button/row if true.
- `row_group` (string): group conditional buttons into same transient row.
- `pairs_with` (string|string[]): pairing hint used alongside can_shrink to create compact rows.
- `insert_first` (bool): non-conditional auto insertion at top of default layout.
- `can_shrink` (bool): allow width shrink in 4-button rows when paired.
- `auto_row_style_width_min_row_size` (int): minimum number of buttons per row to apply auto styling.
- `auto_row_style_width_ratio` (float): width percentage being given to the button when auto styling is applied.
- `vsync` (bool): propagated to button entry.

### Persistent vs transient behavior

Non-conditional (`conditional ~= true`):
- Can appear in Customize buttons menu when `menu_text` is provided.
- Can be toggled/sorted by users through dictionary button customization.
- On fresh installs (no `dict_button_config`), can be auto-added to `default_layout`.

Conditional or transient (`conditional == true`):
- Runtime-only, appended via `extra_layout`.
- Not user-toggleable in persistent customization.
- Usually used for context-dependent actions (review buttons, link-dependent actions, etc).

### Conditional row grouping rules

- If `row_group` is shared, buttons join one transient row.
- Else, each conditional button becomes its own transient row.

### Runtime layout pipeline

At popup build time (`buildButtonLayout`):
1. Built-in buttons are created (`_getButtonPool`).
2. Base layout is selected (default/config/wiki variants).
3. ReaderDictionary injects plugin buttons into pool/layout.
4. Transient `extra_layout` rows are appended.
5. Row styling/shrink logic is applied.

### Ordering

Registered specs are iterated with `ffiUtil.orderedPairs` (alphabetical by key).
This gives deterministic order for:
- default insertion,
- conditional row key discovery,
- and final row composition.

@usage
function MyPlugin:registerDictButtons()
    if self.ui and self.ui.dictionary then
        self.ui.dictionary:addToDictButtons({
            id = "my_custom_action",
            menu_text = _("My custom action"),
            text_func = function(dict_popup)
                return dict_popup._my_custom_action_state and _("Disable action") or _("Enable action")
            end,
            insert_first = true,
            show_func = function(dict_popup)
                return true -- or some condition based on dict_popup
            end,
            callback = function(dict_popup)
                local current = dict_popup._my_custom_action_state == true
                dict_popup._my_custom_action_state = not current
            end,
        })
    end
end
]]

local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local Event = require("ui/event")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local GestureRange = require("ui/gesturerange")
local IconButton = require("ui/widget/iconbutton")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local Math = require("optmath")
local MovableContainer = require("ui/widget/container/movablecontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")
local ScrollTextWidget = require("ui/widget/scrolltextwidget")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local Translator = require("ui/translator")
local Presets = require("ui/presets")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local C_ = _.pgettext
local Input = Device.input
local Screen = Device.screen
local T = require("ffi/util").template
local ffiUtil  = require("ffi/util")
local time = require("ui/time")

--[[
Display quick lookup word definition
]]
local DictQuickLookup = InputContainer:extend{
    results = nil,
    lookupword = nil,
    dictionary = nil,
    dictionary_resource_directory = nil, -- relative path to the dictionary's res folder if it exists
    definition = nil,
    displayword = nil,
    images = nil,
    is_wiki = false,
    is_wiki_fullpage = false,
    is_html = false,
    dict_index = 1,
    width = nil,
    height = nil,
    in_definition_search = false, -- search on an entry's definition
    nt_text_selector_indicator = nil, -- crosshairs for text selection on non-touch devices
    -- sboxes containing highlighted text, quick lookup window tries to not hide the word
    word_boxes = nil,

    -- refresh_callback will be called before we trigger full refresh in onSwipe
    refresh_callback = nil,
    html_dictionary_link_tapped_callback = nil,

    dict_close_callback = nil, -- called when closing DictQuickLookup

    -- Static class member, holds a ref to the currently opened widgets (in instantiation order).
    window_list = {},

    _is_temporary_large_window = false,
}

-- Static variable to hold request data for temporary fullscreen
DictQuickLookup.temp_large_window_request = nil

function DictQuickLookup.getWikiSaveEpubDefaultDir()
    local dir = filemanagerutil.getHomeFolder()
    if dir:sub(-1) ~= "/" then
        dir = dir .. "/"
    end
    return dir .. "Wikipedia"
end

function DictQuickLookup:canSearch()
    if self.is_wiki then
        -- In the Wiki variant of this widget, the Search button is coopted to show and select
        -- between user-defined (or UI+book) languages.
        if #self.wiki_languages > 1 then
            return true
        end
    else
        if self:isDocless() then
            return false
        end
        -- This is to prevent an ineffective button when we're launched from the Reader's menu.
        if self.highlight then
            return true
        end
    end

    return false
end

function DictQuickLookup:init()
    self.dict_font_size = G_reader_settings:readSetting("dict_font_size") or 20
    self.content_face = Font:getFace("cfont", self.dict_font_size)
    local font_size_alt = self.dict_font_size - 4
    if font_size_alt < 8 then
        font_size_alt = 8
    end
    self.image_alt_face = Font:getFace("cfont", font_size_alt)
    self.allow_key_text_selection = Device:hasDPad()
    if self.allow_key_text_selection then
        self.text_selection_started = false
        self.previous_indicator_pos = nil
    end
    self:registerKeyEvents()
    if Device:isTouchDevice() then
        local range = Geom:new{
            x = 0, y = 0,
            w = Screen:getWidth(),
            h = Screen:getHeight(),
        }

        local hold_pan_rate = G_reader_settings:readSetting("hold_pan_rate")
        if not hold_pan_rate then
            hold_pan_rate = Screen.low_pan_rate and 5.0 or 30.0
        end

        self.ges_events = {
            Tap = {
                GestureRange:new{
                    ges = "tap",
                    range = range,
                },
            },
            Swipe = {
                GestureRange:new{
                    ges = "swipe",
                    range = range,
                },
            },
            -- This was for selection of a single word with simple hold
            -- HoldWord = {
            --     GestureRange:new{
            --         ges = "hold",
            --         range = function()
            --             return self.region
            --         end,
            --     },
            --     -- callback function when HoldWord is handled as args
            --     args = function(word)
            --         self.ui:handleEvent(
            --             -- don't pass self.highlight to subsequent lookup, we want
            --             -- the first to be the only one to unhighlight selection
            --             -- when closed
            --             Event:new("LookupWord", word, true, {self.word_box}))
            --     end
            -- },
            -- Allow selection of one or more words (see textboxwidget.lua) :
            HoldStartText = {
                GestureRange:new{
                    ges = "hold",
                    range = range,
                },
            },
            HoldPanText = {
                GestureRange:new{
                    ges = "hold_pan",
                    range = range,
                    rate = hold_pan_rate,
                },
            },
            HoldReleaseText = {
                GestureRange:new{
                    ges = "hold_release",
                    range = range,
                },
                -- callback function when HoldReleaseText is handled as args
                args = function(text, hold_duration, pos0, pos1)
                    if self.ui and self.ui.languagesupport and self.ui.languagesupport:hasActiveLanguagePlugins() and pos0 and pos1 then
                        local lang = self.lang
                        local textbox = nil
                        if self.stw_widget then
                            textbox = self.stw_widget.text_widget
                        end

                        if textbox and textbox.charlist then
                            local result = self.ui.languagesupport:improveWordSelection({
                                text = text,
                                pos0 = pos0,
                                pos1 = pos1,
                            }, textbox, lang)

                            if result then
                                text = result.text
                            end
                        end
                    end

                    -- short hold: same domain; long hold (>=3s): switch domain
                    self:lookupDictionaryOrWikipedia(text, hold_duration >= time.s(3))
                end
            },
            SetTemporaryLargeWindowMode = {
                GestureRange:new{
                    ges = "spread",
                    range = range,
                },
            },
            -- These will be forwarded to MovableContainer after some checks
            ForwardingTouch = { GestureRange:new{ ges = "touch", range = range, }, },
            ForwardingPan = { GestureRange:new{ ges = "pan", range = range, }, },
            ForwardingPanRelease = { GestureRange:new{ ges = "pan_release", range = range, }, },
        }
    end

    self.temp_large_window = DictQuickLookup.temp_large_window_request and DictQuickLookup.temp_large_window_request.is_large_window == true

    -- We no longer support setting a default dict with Tap on title.
    -- self:changeToDefaultDict()
    if DictQuickLookup.temp_large_window_request and DictQuickLookup.temp_large_window_request.dict_index then
        self:changeDictionary(DictQuickLookup.temp_large_window_request.dict_index, true)
        DictQuickLookup.temp_large_window_request.dict_index = nil
        self._is_temporary_large_window = true
    else
        self:changeDictionary(1, true) -- don't call update
    end

    -- And here comes the initial widget layout...
    if self.is_wiki then
        self.wiki_languages, self.wiki_last_language = self.ui.wikipedia:getWikiLanguages()
    end

    -- Bigger window if fullpage Wikipedia article being shown,
    -- or when large windows for dict requested
    local is_large_window = self.is_wiki_fullpage or G_reader_settings:isTrue("dict_largewindow") or self.temp_large_window
    if is_large_window then
        self.width = Screen:getWidth() - 2*Size.margin.default
    else
        self.width = self.width or Screen:getWidth() - Screen:scaleBySize(80) -- user patchable
    end
    local frame_bordersize = Size.border.window
    local inner_width = self.width - 2*frame_bordersize
    -- Height will be computed below, after we build top an bottom
    -- components, when we know how much height they are taking.

    -- Dictionary title
    self.dict_title = TitleBar:new{
        width = inner_width,
        title = self.displaydictname,
        with_bottom_line = true,
        bottom_v_padding = 0, -- padding handled below
        close_callback = function()
            if self.in_definition_search then
                self:endFindInDefinition()
                return true
            end
            self:onClose()
        end,
        close_hold_callback = function() self:onHoldClose() end,
        -- visual hint: title left aligned for dict, centered for Wikipedia
        align = self.is_wiki and "center" or "left",
        show_parent = self,
        lang = self.lang_out,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function()
            if self.is_wiki then
                if self.is_wiki_fullpage then
                    self:showWikiFullOtherLangsMenu()
                else
                    self:showWikiResultsMenu()
                end
            else
                self:onShowResultsMenu()
            end
        end,
        left_icon_hold_callback = not self.is_wiki and function() self:showResultsAltMenu() end or nil,
    }
    -- Scrollable offsets of the various showResults* menus and submenus,
    -- so we can reopen them in the same state they were when closed.
    self.menu_scrolled_offsets = {}
    -- We'll also need to close any opened such menu when closing this DictQuickLookup
    -- (needed if closing all DictQuickLookups via long-press on Close on the top one)
    self.menu_opened = {}

    -- This padding and the resulting width apply to the content
    -- below the title:  lookup word and definition
    local content_padding_h = Size.padding.large
    local content_padding_v = Size.padding.large -- added via VerticalSpan
    self.content_width = inner_width - 2*content_padding_h

    -- Spans between components
    local top_to_word_span = VerticalSpan:new{ width = content_padding_v }
    local word_to_definition_span = VerticalSpan:new{ width = content_padding_v }
    local definition_to_bottom_span = VerticalSpan:new{ width = content_padding_v }

    -- Lookup word
    local word_font_face = "tfont"
    -- Ensure this word doesn't get smaller than its definition
    local word_font_size = math.max(22, self.dict_font_size)
    -- Get the line height of the normal font size, as a base for sizing this component
    if not self.word_line_height then
        local test_widget = TextWidget:new{
            text = "z",
            face = Font:getFace(word_font_face, word_font_size),
        }
        self.word_line_height = test_widget:getSize().h
        test_widget:free()
    end
    if self.is_wiki then
        -- Wikipedia has longer titles, so use a smaller font,
        word_font_size = math.max(18, self.dict_font_size)
    end
    local icon_size = Screen:scaleBySize(32)
    local lookup_height = math.max(self.word_line_height, icon_size)
    -- Edit button
    local lookup_edit_button = IconButton:new{
        icon = "edit",
        width = icon_size,
        height = icon_size,
        padding = 0,
        padding_left = Size.padding.small,
        callback = function()
            -- allow adjusting the queried word
            self:onLookupInputWord(self.word)
        end,
        hold_callback = function()
            -- allow adjusting the current result word
            self:onLookupInputWord(self.lookupword)
        end,
        overlap_align = "right",
        show_parent = self,
    }
    local lookup_edit_button_w = lookup_edit_button:getSize().w
    -- Nb of results (if set)
    local lookup_word_nb
    local lookup_word_nb_w = 0
    if self.displaynb then
        self.displaynb_text = TextWidget:new{
            text = self.displaynb,
            face = Font:getFace("cfont", word_font_size),
            padding = 0, -- smaller height for better aligmnent with icon
        }

        lookup_word_nb = FrameContainer:new{
            margin = 0,
            bordersize = 0,
            padding = 0,
            padding_left = Size.padding.small,
            padding_right = lookup_edit_button_w + Size.padding.default,
            overlap_align = "right",
            self.displaynb_text,
        }
        lookup_word_nb_w = lookup_word_nb:getSize().w
    end
    -- Lookup word
    self.lookup_word_text = TextWidget:new{
        text = self.displayword,
        face = Font:getFace(word_font_face, word_font_size),
        bold = true,
        max_width = self.content_width - math.max(lookup_edit_button_w, lookup_word_nb_w),
        padding = 0, -- to be aligned with lookup_word_nb
        lang = self.lang_in
    }
    -- Group these 3 widgets
    local lookup_word = OverlapGroup:new{
        dimen = {
            w = self.content_width,
            h = lookup_height,
        },
        self.lookup_word_text,
        lookup_edit_button,
        lookup_word_nb, -- last, as this might be nil
    }

    -- Different sets of buttons whether fullpage or not
    local buttons = self:buildButtonLayout()
    -- Bottom buttons get a bit less padding so their line separators
    -- reach out from the content to the borders a bit more
    local buttons_padding = Size.padding.default
    local buttons_width = inner_width - 2*buttons_padding
    self.button_table = ButtonTable:new{
        width = buttons_width,
        buttons = buttons,
        zero_sep = true,
        show_parent = self,
    }

    -- Margin from screen edges
    local margin_top = Size.margin.default
    local margin_bottom = Size.margin.default
    if self.ui and self.ui.view and self.ui.view.footer_visible then
        -- We want to let the footer visible (as it can show time, battery level
        -- and wifi state, which might be useful when spending time reading
        -- definitions or wikipedia articles)
        margin_bottom = margin_bottom + self.ui.view.footer:getHeight()
    end
    local avail_height = Screen:getHeight() - margin_top - margin_bottom
    -- Region in which the window will be aligned center/top/bottom:
    self.region = Geom:new{
        x = 0,
        y = margin_top,
        w = Screen:getWidth(),
        h = avail_height,
    }
    self.align = "center"

    local others_height = frame_bordersize * 2 -- DictQuickLookup border
                        + self.dict_title:getHeight()
                        + top_to_word_span:getSize().h
                        + lookup_word:getSize().h
                        + word_to_definition_span:getSize().h
                        + definition_to_bottom_span:getSize().h
                        + self.button_table:getSize().h

    -- To properly adjust the definition to the height of text, we need
    -- the line height a ScrollTextWidget will use for the current font
    -- size (we'll then use this perfect height for ScrollTextWidget,
    -- but also for ScrollHtmlWidget, where it doesn't matter).
    if not self.definition_line_height then
        local test_widget = ScrollTextWidget:new{
            text = "z",
            face = self.content_face,
            width = self.content_width,
            height = self.definition_height,
            for_measurement_only = true, -- flag it as a dummy, so it won't trigger any bogus repaint/refresh...
        }
        self.definition_line_height = test_widget:getLineHeight()
        test_widget:free(true)
    end

    if is_large_window then
        -- Available height for definition + components
        self.height = avail_height
        self.definition_height = self.height - others_height
        local nb_lines = math.floor(self.definition_height / self.definition_line_height)
        self.definition_height = nb_lines * self.definition_line_height
        local pad = self.height - others_height - self.definition_height
        -- put that unused height on the above span
        word_to_definition_span.width = word_to_definition_span.width + pad
    else
        -- Definition height was previously computed as 0.5*0.7*screen_height, so keep
        -- it that way. Components will add themselves to that.
        self.definition_height = math.floor(avail_height * 0.5 * 0.7)
        -- But we want it to fit to the lines that will show, to avoid
        -- any extra padding
        local nb_lines = Math.round(self.definition_height / self.definition_line_height)
        self.definition_height = nb_lines * self.definition_line_height
        self.height = self.definition_height + others_height
        if self.word_boxes and #self.word_boxes > 0 then
            -- Try to not hide the highlighted word. We don't want to always
            -- get near it if we can stay center, so that more context around
            -- the word is still visible with the dict result.
            -- But if we were to be drawn over the word, move a bit if possible.

            -- In most cases boxes will be a single sbox, but handle multiple
            -- sboxes by taking the top and bottom y values.
            local word_box_top
            local word_box_bottom
            for _, box in ipairs(self.word_boxes) do
                local box_top = box.y
                local box_bottom = box.y + box.h
                if not word_box_top or word_box_top > box_top then
                    word_box_top = box_top
                end
                if not word_box_bottom or word_box_bottom < box_bottom then
                    word_box_bottom = box_bottom
                end
            end

            -- Don't stick to the box, ensure a minimal padding between box and
            -- window.
            word_box_top = word_box_top - Size.padding.small
            word_box_bottom = word_box_bottom + Size.padding.small

            local half_visible_height = (avail_height - self.height) / 2
            if word_box_bottom > half_visible_height and word_box_top <= half_visible_height + self.height then
                -- word would be covered by our centered window
                if word_box_bottom <= avail_height - self.height then
                    -- Window can be moved just below word
                    self.region.y = word_box_bottom
                    self.region.h = self.region.h - word_box_bottom
                    self.align = "top"
                elseif word_box_top > self.height then
                    -- Window can be moved just above word
                    self.region.y = 0
                    self.region.h = word_box_top
                    self.align = "bottom"
                end
            end
        end
    end

    -- Instantiate self.text_widget
    self:_instantiateScrollWidget()

    -- word definition
    self.definition_widget = FrameContainer:new{
        padding = 0,
        padding_left = content_padding_h,
        padding_right = content_padding_h,
        margin = 0,
        bordersize = 0,
        self.text_widget,
    }

    self.dict_frame = FrameContainer:new{
        radius = Size.radius.window,
        bordersize = frame_bordersize,
        padding = 0,
        margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "left",
            self.dict_title,
            top_to_word_span,
            -- word
            CenterContainer:new{
                dimen = Geom:new{
                    w = inner_width,
                    h = lookup_word:getSize().h,
                },
                lookup_word,
            },
            word_to_definition_span,
            -- definition
            CenterContainer:new{
                dimen = Geom:new{
                    w = inner_width,
                    h = self.definition_widget:getSize().h,
                },
                self.definition_widget,
            },
            definition_to_bottom_span,
            -- buttons
            CenterContainer:new{
                dimen = Geom:new{
                    w = inner_width,
                    h = self.button_table:getSize().h,
                },
                self.button_table,
            }
        }
    }

    self.movable = MovableContainer:new{
        -- We'll handle these events ourselves, and call appropriate
        -- MovableContainer's methods when we didn't process the event
        ignore_events = {
            -- These have effects over the definition widget, and may
            -- or may not be processed by it
            "swipe", "hold", "hold_release", "hold_pan",
            -- These do not have direct effect over the definition widget,
            -- but may happen while selecting text: we need to check
            -- a few things before forwarding them
            "touch", "pan", "pan_release",
        },
        is_movable_with_keys = false,
        self.dict_frame,
    }

    self[1] = WidgetContainer:new{
        align = self.align,
        dimen = self.region,
        self.movable,
    }

    -- NT: add dict_title.left_button and lookup_edit_button to FocusManager.
    -- It is better to add these two buttons into self.movable, but it is not a FocusManager.
    -- Only self.button_table is a FocusManager, so the workaround is inserting these two buttons into self.button_table.layout.
    if Device:hasDPad() and not (Device:hasScreenKB() or Device:hasKeyboard()) then
        table.insert(self.button_table.layout, 1, { self.dict_title.left_button })
        table.insert(self.button_table.layout, 2, { lookup_edit_button })
        -- Refocus on the updated layout
        self.button_table:refocusWidget()
    end

    -- We're a new window
    table.insert(DictQuickLookup.window_list, self)
end

function DictQuickLookup:registerKeyEvents()
    if Device:hasKeys() then
        self.key_events.ReadPrevResult = { { Input.group.PgBack } }
        self.key_events.ReadNextResult = { { Input.group.PgFwd } }
        self.key_events.CloseWithKeys = { { Input.group.Back } }
        self.key_events.MenuKeyPress = { { "Menu" } }
        if Device:hasScreenKB() or Device:hasKeyboard() then
            local modifier = Device:hasScreenKB() and "ScreenKB" or "Shift"
            self.key_events.ChangeToPrevDict = { { modifier, Input.group.PgBack } }
            self.key_events.ChangeToNextDict = { { modifier, Input.group.PgFwd } }
            self.key_events.HoldClose = { { modifier, "Back" } }
            self.key_events.SetTemporaryLargeWindowMode = { { modifier, "Home" } }
            self.key_events.TextSelectorModifierPress = { { modifier, "Press" } }
            self.key_events.StartOrUpTextSelectorIndicator   = { { modifier, "Up" },   event = "StartOrMoveTextSelectorIndicator", args = { 0, -1, true } }
            self.key_events.StartOrDownTextSelectorIndicator = { { modifier, "Down" }, event = "StartOrMoveTextSelectorIndicator", args = { 0,  1, true } }
            self.key_events.FastLeftTextSelectorIndicator  = { { modifier, "Left" },  event = "FindInTextOrMoveSelectorIndicator", args = { -1, 0, true } }
            self.key_events.FastRightTextSelectorIndicator = { { modifier, "Right" }, event = "FindInTextOrMoveSelectorIndicator", args = { 1,  0, true } }
            if Device:hasKeyboard() then
                self.key_events.LookupInputWordClear = { { Input.group.AlphaNumeric }, { "Shift", Input.group.AlphaNumeric }, event = "LookupInputWord" }
                self.key_events.LookupInputWordEmpty = { { " " }, event = "LookupInputWord" }
                if G_reader_settings:nilOrFalse("backspace_as_back") then
                    -- We need to concat here so that the 'del' event press, which propagates to inputText (desirable for previous key_event,
                    -- i.e., LookupInputWordClear) does not remove the last char of self.word
                    self.key_events.LookupInputWord = { { Device:hasSymKey() and "Del" or "Backspace" }, args = self.word .." " }
                end
            else
                -- single key press of the modifier key ScreenKB
                self.key_events.LookupInputWord = { { "ScreenKBPress" }, args = self.word }
            end
        end
        if Device:hasDPad() then
            self.key_events.TextSelectorPress          = { { "Press" } }
            self.key_events.UpTextSelectorIndicator    = { { "Up" },    event = "MoveTextSelectorIndicator", args = { 0, -1 } }
            self.key_events.DownTextSelectorIndicator  = { { "Down" },  event = "MoveTextSelectorIndicator", args = { 0,  1 } }
            self.key_events.RightTextSelectorIndicator = { { "Right" }, event = "MoveTextSelectorIndicator", args = { 1,  0 } }
            if not Device:hasFewKeys() then
                self.key_events.LeftTextSelectorIndicator = { { "Left" },  event = "MoveTextSelectorIndicator", args = { -1, 0 } }
            end
        end
    end
end
DictQuickLookup.onPhysicalKeyboardConnected = DictQuickLookup.registerKeyEvents

-- Whether currently DictQuickLookup is working without a document.
function DictQuickLookup:isDocless()
    return self.ui == nil or self.ui.highlight == nil
end

function DictQuickLookup:_getButtonPool()
    local prev_dict_text = "◁◁"
    local next_dict_text = "▷▷"
    if BD.mirroredUILayout() then
        prev_dict_text, next_dict_text = next_dict_text, prev_dict_text
    end

    local pool = {
        save = {
            id = "save",
            text = _("Save as EPUB"),
            callback = function()
                local InfoMessage = require("ui/widget/infomessage")
                local ConfirmBox = require("ui/widget/confirmbox")
                -- We should have a self.lang set, but let's have a fallback
                local lang = self.lang or self.wiki_languages[1]
                -- Find a directory to save file into
                local dir
                if G_reader_settings:isTrue("wikipedia_save_in_book_dir") and not self:isDocless() then
                    local last_file = G_reader_settings:readSetting("lastfile")
                    dir = last_file and last_file:match("(.*)/")
                end
                dir = dir or G_reader_settings:readSetting("wikipedia_save_dir") or DictQuickLookup.getWikiSaveEpubDefaultDir()
                if not util.pathExists(dir) then
                    lfs.mkdir(dir)
                end
                -- Just to be safe (none of the invalid chars, except ':' for uninteresting
                -- Portal: or File: wikipedia pages, should be in lookupword)
                local filename = self.lookupword .. "."..string.upper(lang)..".epub"
                filename = util.getSafeFilename(filename, dir):gsub("_", " ")
                local epub_path = dir .. "/" .. filename
                UIManager:show(ConfirmBox:new{
                    text = T(_("Save as %1?"), BD.filename(filename)),
                    ok_callback = function()
                        UIManager:scheduleIn(0.1, function()
                            local Wikipedia = require("ui/wikipedia")
                            Wikipedia:createEpubWithUI(epub_path, self.lookupword, lang, function(success)
                                if success then
                                    UIManager:show(ConfirmBox:new{
                                        text = T(_("Article saved to:\n%1\n\nWould you like to read the downloaded article now?"), BD.filepath(epub_path)),
                                        ok_callback = function()
                                            -- close all dict/wiki windows, without scheduleIn(highlight.clear())
                                            self:onHoldClose(true)
                                            -- close current ReaderUI in 1 sec, and create a new one
                                            UIManager:scheduleIn(1.0, function()
                                                UIManager:broadcastEvent(Event:new("SetupShowReader"))

                                                if self.ui then
                                                    -- close Highlight menu if any still shown
                                                    if self.ui.highlight and self.ui.highlight.highlight_dialog then
                                                        self.ui.highlight:onClose()
                                                    end
                                                    self.ui:onClose()
                                                end

                                                local ReaderUI = require("apps/reader/readerui")
                                                ReaderUI:showReader(epub_path)
                                            end)
                                        end,
                                    })
                                else
                                    UIManager:show(InfoMessage:new{
                                        text = _("Saving Wikipedia article failed or interrupted."),
                                    })
                                end
                            end)
                        end)
                    end
                })
            end,
        },
        close = {
            id = "close",
            text = _("Close"),
            callback = function()
                self:onClose()
            end,
            hold_callback = function()
                self:onHoldClose()
            end,
        },
        prev_dict = {
            id = "prev_dict",
            text = prev_dict_text,
            vsync = true,
            pairs_with = "next_dict",
            can_shrink = true,
            enabled = self:isPrevDictAvaiable(),
            callback = function()
                self:onChangeToPrevDict()
            end,
            hold_callback = function()
                self:changeToFirstDict()
            end,
        },
        highlight = {
            id = "highlight",
            text = _("Highlight"),
            enabled = not self:isDocless() and self.highlight ~= nil,
            callback = function()
                self.save_highlight = not self.save_highlight
                -- Just update, repaint and refresh *this* button
                local this = self.button_table:getButtonById("highlight")
                this:setText(self.save_highlight and _("Unhighlight") or _("Highlight"), this.width)
                this:refresh()
            end,
        },
        next_dict = {
            id = "next_dict",
            text = next_dict_text,
            vsync = true,
            pairs_with = "prev_dict",
            can_shrink = true,
            enabled = self:isNextDictAvaiable(),
            callback = function()
                self:onChangeToNextDict()
            end,
            hold_callback = function()
                self:changeToLastDict()
            end,
        },
        wikipedia = {
            id = "wikipedia",
            -- if dictionary result, do the same search on wikipedia
            -- if already wiki, get the full page for the current result
            text_func = function()
                if self.is_wiki then
                    -- @translators Full Wikipedia article.
                    return C_("Wikipedia", "Full article")
                else
                    return _("Wikipedia")
                end
            end,
            callback = function()
                UIManager:scheduleIn(0.1, function()
                    self:lookupWikipedia(self.is_wiki) -- will get_fullpage if is_wiki
                end)
            end,
        },
        translate = {
            id = "translate",
            text = _("Translate"),
            enabled = not self:isDocless(),
            callback = function()
                Translator:showTranslation(self.lookupword, true)
            end,
        },
        -- Allow selecting a different wikipedia language, or Search in book if dict window
        search = {
            id = "search",
            text = self.is_wiki and C_("Wikipedia", "Language").." \u{2261}" or _("Search"),
            enabled = self:canSearch(),
            callback = function()
                if self.is_wiki then
                    local button_dialog
                    local lang_buttons = {}
                    for idx, lang in ipairs(self.wiki_languages) do
                        local bold = lang == self.lang -- bold the language currently shown
                        local row = {
                            {
                                text = lang,
                                font_bold = bold,
                                align = "left",
                                callback = function()
                                    self.ui.wikipedia:setLastSelectedLanguage(lang)
                                    self:lookupWikipedia(false, nil, nil, lang)
                                    self:onClose(true)
                                end,
                            },
                        }
                        -- Show them in reverse, so first/preferred ones are at the bottom near the button where the user tap'ed
                        table.insert(lang_buttons, 1, row)
                    end
                    local search_btn = self.button_table:getButtonById("search")
                    button_dialog = ButtonDialog:new{
                        buttons = lang_buttons,
                        width = search_btn.dimen.w,
                        anchor = function()
                            return Geom:new{
                                x = search_btn.dimen.x,
                                -- We want its bottom border overlapping the whole DictQuickLookup window bottom border
                                y = self.dict_frame.dimen.y + self.dict_frame.dimen.h,
                            }
                        end,
                        tap_close_callback = function()
                            self.menu_opened[button_dialog] = nil
                        end
                    }
                    self.menu_opened[button_dialog] = true
                    UIManager:show(button_dialog)
                else
                    self.ui:handleEvent(Event:new("HighlightSearch"))
                    self:onClose(true) -- don't unhighlight (or we might erase a search hit)
                end
            end,
        },
        copy = {
            id = "copy",
            text = C_("Text", "Copy"),
            enabled = Device:hasClipboard(),
            callback = function()
                Device.input.setClipboardText(util.cleanupSelectedText(self.word))
                local Notification = require("ui/widget/notification")
                UIManager:show(Notification:new{
                    text = _("Selection copied to clipboard."),
                })
            end,
        },
        text_selection = {
            id = "text_selection",
            text = _("Text selection"),
            callback = function()
                self:onStartTextSelectorIndicator()
            end,
        },
        link = {
            id = "link",
            text = _("Follow Link"),
            callback = function()
                local link = self.selected_link.link or self.selected_link
                self.ui.link:onGotoLink(link)
                self:onClose()
            end
        },
    }
    return pool
end

-- Checks whether a given id is already present inside a layout table.
function DictQuickLookup.layoutContainsButtonId(layout, button_id)
    if not layout then return false end
    for r = 1, #layout do
        local r_buttons = layout[r]
        for b = 1, #r_buttons do
            if r_buttons[b] == button_id then return true end
        end
    end
    return false
end

function DictQuickLookup:populatePluginButtons(pool, default_layout, extra_layout)
    local dict_buttons = self.ui.dictionary._dict_buttons
    if not dict_buttons then return end

    local conditional_rows = {}
    local conditional_row_order = {}

    local function add_conditional_button(row_key, button_id)
        local row = conditional_rows[row_key]
        if not row then
            row = {}
            conditional_rows[row_key] = row
            table.insert(conditional_row_order, row_key)
        end
        for _, existing in ipairs(row) do
            if existing == button_id then
                return
            end
        end
        table.insert(row, button_id)
    end

    for id, spec in ffiUtil.orderedPairs(dict_buttons) do
        local show = true
        if spec.show_func then
            show = spec.show_func(self)
        end
        if show then
            local button = {
                id = spec.id,
                text = spec.text,
                text_func = spec.text_func,
                font_bold = spec.font_bold,
                auto_row_style_width_min_row_size = spec.auto_row_style_width_min_row_size,
                auto_row_style_width_ratio = spec.auto_row_style_width_ratio,
                width = spec.width,
                vsync = spec.vsync,
                pairs_with = spec.pairs_with,
                can_shrink = spec.can_shrink,
                callback = spec.callback and function()
                    return spec.callback(self)
                end,
                hold_callback = spec.hold_callback and function()
                    return spec.hold_callback(self)
                end,
            }
            if spec.enable_func then
                button.enabled = spec.enable_func(self)
            elseif spec.enabled ~= nil then
                button.enabled = spec.enabled
            end

            pool[spec.id] = button

            if spec.conditional then
                local row_key = spec.row_group
                add_conditional_button(row_key or spec.id, spec.id)
            elseif default_layout and not self.layoutContainsButtonId(default_layout, spec.id) then
                local i = spec.insert_first and 1 or (#default_layout + 1)
                table.insert(default_layout, i, { spec.id })
            end
            logger.dbg("DictQuickLookup", id..": populated dict quick button")
        end
    end

    for _, row_key in ipairs(conditional_row_order) do
        local row = conditional_rows[row_key]
        if #row > 0 then
            table.insert(extra_layout, row)
        end
    end
end

function DictQuickLookup:buildButtonLayout()
    local pool = self:_getButtonPool()
    if self.is_wiki_fullpage then
        -- Wiki fullpage has a fixed, non-configurable layout
        return { { pool.save, pool.close } }
    end
    local buttons = {}
    local default_layout = nil
    if G_reader_settings:hasNot("dict_button_config") or self.is_wiki then
        default_layout = self.ui.dictionary.default_layout
    end
    local extra_layout = {} -- transient buttons.
    if not self.is_wiki and self.selected_link ~= nil then
        -- If selecting a word, which is part of a link (should be rare),
        -- append a new row with a single button to follow this link.
        table.insert(extra_layout, { "link" })
    end
    if self.ui and self.ui.dictionary then
        self:populatePluginButtons(pool, default_layout, extra_layout)
    end

    local button_layout
    -- Wiki has a fixed, non-configurable layout (yet!)
    if self.is_wiki then
        button_layout = default_layout
    else
        -- We must do util.tableDeepCopy here so we don't accidentally save
        -- transient buttons into user settings!
        local config = G_reader_settings:readSetting("dict_button_config")
        button_layout = util.tableDeepCopy(config and config.layout or default_layout)
    end

    local frame_bordersize = Size.border.window
    local inner_width = self.width - 2 * frame_bordersize
    local buttons_width = inner_width - 2 * Size.padding.default

    local function applyAutoRowStyle(row)
        local row_size = #row
        if row_size == 0 then return end
        for _, btn in ipairs(row) do
            local width_min = btn.auto_row_style_width_min_row_size
            local width_ratio = btn.auto_row_style_width_ratio
            if width_min and width_ratio then
                if row_size >= width_min and not btn.width then
                    btn.width = math.floor(buttons_width * width_ratio)
                end
            end
        end
    end

    for _, extra_row in ipairs(extra_layout) do
        table.insert(button_layout, extra_row)
    end
    local has_shrinkable_buttons = false
    for _, row_ids in ipairs(button_layout) do
        local new_row = {}
        for _, btn_id in ipairs(row_ids) do
            local button = pool[btn_id]
            if button then
                if button.can_shrink and button.pairs_with then
                    has_shrinkable_buttons = true
                end
                table.insert(new_row, button)
            end
        end
        if #new_row > 0 then
            applyAutoRowStyle(new_row)
            table.insert(buttons, new_row)
        end
    end

    -- Make shrinkable paired buttons smaller when they share a 4-button row.
    if has_shrinkable_buttons then
        -- 15% * 2 = 30%, thus we allow 70% for the remaining two buttons
        -- so 35% each, which is roughly the size of buttons in a 3-button row.
        local fifteen_percent = math.floor(buttons_width * 0.15)

        local function btn_has_pair(btn, row_button_ids)
            local pairs_with = btn.pairs_with
            if type(pairs_with) == "table" then
                for _, id in ipairs(pairs_with) do
                    if row_button_ids[id] then return true end
                end
                return false
            end
            return pairs_with and row_button_ids[pairs_with] == true
        end

        local function try_shrink_row(row)
            if #row ~= 4 then return false end

            local row_has_shrink_candidate = false
            local has_custom_width = false
            local row_button_ids = {}
            for _, btn in ipairs(row) do
                row_button_ids[btn.id] = true
                if btn.width then
                    has_custom_width = true
                end
                if btn.can_shrink and btn.pairs_with then
                    row_has_shrink_candidate = true
                end
            end

            if not row_has_shrink_candidate then return false end

            if not has_custom_width then
                for _, btn in ipairs(row) do
                    if btn.can_shrink and btn_has_pair(btn, row_button_ids) then
                        btn.width = fifteen_percent
                    end
                end
            end
            return true
        end

        for _, row in ipairs(buttons) do
            if try_shrink_row(row) then break end
        end
    end -- if has_shrinkable_buttons
    return buttons
end

function DictQuickLookup:getHtmlDictionaryCss()
    -- Using Noto Sans because Nimbus doesn't contain the IPA symbols.
    -- 'line-height: 1.3' to have it similar to textboxwidget,
    -- and follow user's choice on justification
    local css_justify = G_reader_settings:nilOrTrue("dict_justify") and "text-align: justify;" or ""
    local css = [[
        @page {
            margin: 0;
            font-family: 'Noto Sans';
        }

        body {
            margin: 0;
            line-height: 1.3;
            ]]..css_justify..[[
        }

        blockquote, dd {
            margin: 0 1em;
        }

        ol, ul, menu {
            margin: 0; padding: 0 1.7em;
        }
    ]]
    -- For reference, MuPDF declarations with absolute units:
    --  "blockquote{margin:1em 40px}"
    --  "dd{margin:0 0 0 40px}"
    --  "ol,ul,menu {margin:1em 0;padding:0 0 0 30pt}"
    --  "hr{border-width:1px;}"
    --  "td,th{padding:1px}"
    --
    -- MuPDF doesn't currently scale CSS pixels, so we have to use a font-size based measurement.
    -- Unfortunately MuPDF doesn't properly support `rem` either, which it bases on a hard-coded
    -- value of `16px`, so we have to go with `em` (or `%`).
    --
    -- These `em`-based margins can vary slightly, but it's the best available compromise.
    --
    -- We also keep left and right margin the same so it'll display as expected in RTL.
    -- Because MuPDF doesn't currently support `margin-start`, this results in a slightly
    -- unconventional but hopefully barely noticeable right margin for <dd>.
    --
    -- For <ul> and <ol>, bullets and numbers are displayed in the margin/padding, so
    -- we need a bit more for them to not get truncated (1.7em allows for 2 digits list
    -- item numbers). Unfortunately, because we want this also for RTL, this space is
    -- wasted on the other side...

    if self.css then
        return css .. self.css
    end
    return css
end

-- Used in init & update to instantiate the Scroll*Widget that self.text_widget points to
function DictQuickLookup:_instantiateScrollWidget()
    if self.is_html then
        self.shw_widget = ScrollHtmlWidget:new{
            html_body = self.definition,
            html_resource_directory = self.dictionary_resource_directory,
            css = self:getHtmlDictionaryCss(),
            default_font_size = Screen:scaleBySize(self.dict_font_size),
            width = self.content_width,
            height = self.definition_height,
            dialog = self,
            highlight_text_selection = true,
            html_link_tapped_callback = function(link)
                self.html_dictionary_link_tapped_callback(self.dictionary, link)
            end,
            on_clear_search = function()
                self.in_definition_search = false
                self.shw_widget:setTapScrollEnabled(true)
            end,
            -- We need to override the widget's paintTo method to draw our indicator
            paintTo = self.allow_key_text_selection and function(widget, bb, x, y)
                -- Call original paintTo from ScrollHtmlWidget
                ScrollHtmlWidget.paintTo(widget, bb, x, y)
                -- Draw our indicator on top if we have one
                self:_paintTextSelectorIndicator(bb)
            end or nil,
        }
        self.text_widget = self.shw_widget
    else
        self.stw_widget = ScrollTextWidget:new{
            text = self.definition,
            face = self.content_face,
            width = self.content_width,
            height = self.definition_height,
            dialog = self,
            justified = G_reader_settings:nilOrTrue("dict_justify"), -- allow for disabling justification
            lang = self.lang and self.lang:lower() or self.lang_out,
            para_direction_rtl = self.rtl_lang,     -- only available on wikipedia results
            auto_para_direction = not self.is_wiki, -- only for dict results (we don't know their lang)
            image_alt_face = self.image_alt_face,
            images = self.images,
            highlight_text_selection = true,
            on_clear_search = function()
                self.in_definition_search = false
                self.stw_widget:setTapScrollEnabled(true)
            end,
            -- We need to override the widget's paintTo method to draw our indicator
            paintTo = self.allow_key_text_selection and function(widget, bb, x, y)
                -- Call original paintTo from ScrollTextWidget
                ScrollTextWidget.paintTo(widget, bb, x, y)
                -- Draw our indicator on top if we have one
                self:_paintTextSelectorIndicator(bb)
            end or nil,
        }
        self.text_widget = self.stw_widget
    end
end

function DictQuickLookup:update()
    -- Only free the core definition widgets to release their MuPDF instances,
    -- scheduled image updates, and heavy layout arrays.
    -- Do NOT arbitrarily free self[1] as this cascades down to the bottom
    -- buttons, permanently and irrecoverebly blanking out long-text buttons.
    if self.text_widget and self.text_widget.free then
        self.text_widget:free()
    end

    -- Update TextWidgets
    self.dict_title:setTitle(self.displaydictname)
    if self.displaynb then
        self.displaynb_text:setText(self.displaynb)
    end
    self.lookup_word_text:setText(self.displayword)
    self.lookup_word_text.lang = self.lang_in

    -- Update Buttons
    if not self.is_wiki_fullpage then
        local prev_dict_btn = self.button_table:getButtonById("prev_dict")
        if prev_dict_btn then
            prev_dict_btn:enableDisable(self:isPrevDictAvaiable())
        end
        local next_dict_btn = self.button_table:getButtonById("next_dict")
        if next_dict_btn then
            next_dict_btn:enableDisable(self:isNextDictAvaiable())
        end
    end

    -- Update main text widgets
    self._text_selector_view = nil -- these may be reused: have _checkTextSelectorView() look for words again
    if self.is_html and self.shw_widget then
        -- Reuse our ScrollHtmlWidget (self.shw_widget)
        -- NOTE: The recursive free via our WidgetContainer (self[1]) above already released the previous MµPDF document instance ;)
        self.text_widget.htmlbox_widget:setContent(self.definition, self:getHtmlDictionaryCss(), Screen:scaleBySize(self.dict_font_size), nil, nil, self.dictionary_resource_directory)
        -- Scroll back to top
        self.text_widget:resetScroll()
    elseif not self.is_html and self.stw_widget then
        -- Reuse our ScrollTextWidget (self.stw_widget)
        -- Update properties that may change across results (as done in DictQuickLookup:_instantiateScrollWidget())
        self.text_widget.text_widget.text = self.definition
        self.text_widget.text_widget.charlist = nil -- (required when use_xtext=false for proper re-init)
        self.text_widget.text_widget.lang = self.lang and self.lang:lower() or self.lang_out
        self.text_widget.text_widget.para_direction_rtl = self.rtl_lang
        self.text_widget.text_widget.images = self.images
        -- Scroll back to the top, àla TextBoxWidget:scrollToTop
        self.text_widget.text_widget.virtual_line_num = 1
        -- NOTE: The recursive free via our WidgetContainer (self[1]) above already free'd us ;)
        self.text_widget.text_widget:init()
        -- Reset the scrollbar's state
        self.text_widget:resetScroll()
    else
        -- We jumped from HTML to Text (or vice-versa), we need a new widget instance
        self:_instantiateScrollWidget()
        -- Update *all* the references to self.text_widget
        self.definition_widget[1] = self.text_widget
        -- Destroy the previous "opposite type" widget
        if self.is_html then
            self.stw_widget = nil
        else
            self.shw_widget = nil
        end
    end

    -- If we're translucent, reset alpha to make the new definition actually readable.
    if self.movable.alpha then
        self.movable.alpha = nil
    end

    UIManager:setDirty(self, function()
        return "partial", self.dict_frame.dimen
    end)
end

function DictQuickLookup:onSetTemporaryLargeWindowMode()
    self:setTemporaryLargeWindowMode()
    return true
end

function DictQuickLookup:setTemporaryLargeWindowMode()
    if self.temp_large_window then return false end
    if self.is_wiki_fullpage or G_reader_settings:isTrue("dict_largewindow") then return false end

    -- Remove ourselves from window_list before creating the new instance, onHoldClose won't like it if we still exist.
    for i = #DictQuickLookup.window_list, 1, -1 do
        if DictQuickLookup.window_list[i] == self then
            table.remove(DictQuickLookup.window_list, i)
            break
        end
    end
    -- We want to remember the current dict_index (e.g. 5/7), so that it can be restored later.
    DictQuickLookup.temp_large_window_request = {
        dict_index = self.dict_index,
        is_large_window = true, -- note: any would-be child window will also open in fullscreen mode.
    }
    -- Re-trigger the lookup, and close this instance _after_ the new one is created.
    if self.is_wiki then
        self.ui:handleEvent(Event:new("LookupWikipedia", self.word, self.is_sane_word, self.word_boxes, false, self.lang, function() self:onClose(true) end))
    else
        self.ui:handleEvent(Event:new("LookupWord", self.word, true, self.word_boxes, self.highlight, nil, function() self:onClose(true) end))
    end
    return true
end

function DictQuickLookup:getInitialVisibleArea()
    -- Some positioning happens only at paintTo() time, but we want
    -- to know this before. So, do a bit like WidgetContainer does
    -- (without any MovableContainer offset)
    local dict_size = self.dict_frame:getSize()
    local area = Geom:new{
        w = dict_size.w,
        h = dict_size.h,
        x = self.region.x + math.floor((self.region.w - dict_size.w)/2)
    }
    if self.align == "top" then
        area.y = self.region.y
    elseif self.align == "bottom" then
        area.y = self.region.y + self.region.h - dict_size.h
    elseif self.align == "center" then
        area.x = self.region.y + math.floor((self.region.h - dict_size.h)/2)
    end
    return area
end

function DictQuickLookup:onCloseWidget()
    -- Our TextBoxWidget/HtmlBoxWidget/TextWidget/ImageWidget are proper child widgets,
    -- so this event will propagate to 'em, and they'll free their resources.

    -- What's left is stuff that isn't directly in our widget tree...
    if self.images_cleanup_needed then
        logger.dbg("freeing lookup results images blitbuffers")
        for _, r in ipairs(self.results) do
            if r.images and #r.images > 0 then
                for _, im in ipairs(r.images) do
                    if im.bb then im.bb:free() end
                    if im.hi_bb then im.hi_bb:free() end
                end
            end
        end
    end

    -- Drop our ref from the static class member
    for i = #DictQuickLookup.window_list, 1, -1 do
        local window = DictQuickLookup.window_list[i]
        -- We should only find a single match, but, better safe than sorry...
        if window == self then
            table.remove(DictQuickLookup.window_list, i)
        end
    end

    -- NOTE: Drop region to make it a full-screen flash
    UIManager:setDirty(nil, function()
        return "flashui", nil
    end)
end

function DictQuickLookup:onShow()
    UIManager:setDirty(self, function()
        return "flashui", self.dict_frame.dimen
    end)
    return true
end

function DictQuickLookup:isPrevDictAvaiable()
    return self.dict_index > 1
end

function DictQuickLookup:isNextDictAvaiable()
    return self.dict_index < #self.results
end

function DictQuickLookup:onChangeToPrevDict()
    if self:isPrevDictAvaiable() then
        self:changeDictionary(self.dict_index - 1)
    elseif #self.results > 1 then -- restart at end if first reached
        self:changeDictionary(#self.results)
    end
end

function DictQuickLookup:onChangeToNextDict()
    if self:isNextDictAvaiable() then
        self:changeDictionary(self.dict_index + 1)
    elseif #self.results > 1 then -- restart at first if end reached
        self:changeDictionary(1)
    end
end

function DictQuickLookup:changeToFirstDict()
    if self:isPrevDictAvaiable() then
        self:changeDictionary(1)
    end
end

function DictQuickLookup:changeToLastDict()
    if self:isNextDictAvaiable() then
        self:changeDictionary(#self.results)
    end
end

function DictQuickLookup:changeDictionary(index, skip_update)
    if not self.results[index] then return end
    self.dict_index = index
    self.dictionary = self.results[index].dict
    self.dictionary_resource_directory = self.results[index].dictionary_resource_directory
    self.lookupword = self.results[index].word
    self.definition = self.results[index].definition
    self.is_wiki_fullpage = self.results[index].is_wiki_fullpage
    self.is_html = self.results[index].is_html
    self.css = self.results[index].css
    self.lang = self.results[index].lang
    local ifo_lang = self.results[index].ifo_lang
    self.lang_in = ifo_lang and ifo_lang.lang_in or nil
    self.lang_out = ifo_lang and ifo_lang.lang_out or nil
    self.rtl_lang = self.results[index].rtl_lang
    self.images = self.results[index].images
    if self.images and #self.images > 0 then
        -- We'll be giving some images to textboxwidget that will
        -- load and display them. We'll need to free these blitbuffers
        -- when we're done.
        self.images_cleanup_needed = true
    end
    if self.in_definition_search then
        local _, content_widget = self:_getScrollAndContentWidgets()
        if content_widget and content_widget.clearSearch then
            content_widget:clearSearch() -- self.in_definition_search gets set false here
        end
    end
    if self.is_wiki_fullpage then
        self.displayword = self.lookupword
        self.displaynb = nil
    else
        self.displayword = self.lookupword
        -- show "dict_index / nbresults" so we know where we're at and what's yet to see
        self.displaynb = T("%1 / %2", index, #self.results)
        -- add queried word to 1st result's definition, so we can see
        -- what was the selected text and if we selected wrong
        if index == 1 then
            self:addQueryWordToResult()
        end
    end
    self.displaydictname = self.dictionary
    if self.preferred_dictionaries then
        -- If current result is from a preferred dictionary, prepend dict name
        -- (shown in the window title) with its preference number
        for idx, name in ipairs(self.preferred_dictionaries) do
            if self.dictionary == name then
                -- Use number in circle symbol (U+2460...2473)
                local symbol = util.unicodeCodepointToUtf8(0x245F + (idx < 20 and idx or 20))
                self.displaydictname = symbol .. " " .. self.displaydictname
                break
            end
        end
    end

    -- Don't call update when called from init
    if not skip_update then
        self:update()
    end
end

function DictQuickLookup:addQueryWordToResult()
    -- Extracted to a separate method so it can be removed by user patches.
    if self.is_html then
        self.definition = self.definition.."<br/>_______<br/>"
    else
        self.definition = self.definition.."\n_______\n"
    end
    self.definition = self.definition..T(_("(query : %1)"), self.word)
end

--[[ No longer used
function DictQuickLookup:changeToDefaultDict()
    if self.dictionary then
        -- dictionaries that have definition of the first word(accurate word)
        -- excluding Fuzzy queries.
        local n_accurate_dicts = nil
        local default_word = self.results[1].word
        for i=1, #self.results do
            if self.results[i].word == default_word then
                n_accurate_dicts = i
            else
                break
            end
        end
        -- change to dictionary specified by self.dictionary
        for i=1, n_accurate_dicts do
            if self.results[i].dict == self.dictionary then
                self:changeDictionary(i)
                break
            end
            -- cannot find definition in default dictionary
            if i == n_accurate_dicts then
                self:changeDictionary(1)
            end
        end
    else
        self:changeDictionary(1)
    end
end
]]--

function DictQuickLookup:onReadNextResult()
    self:onChangeToNextDict()
    return true
end

function DictQuickLookup:onReadPrevResult()
    local prev_index = self.dict_index
    self:onChangeToPrevDict()
    if self.dict_index ~= prev_index then
        -- Jump directly to bottom of previous dict definition
        -- to keep "continuous reading with tap" consistent
        self.definition_widget[1]:scrollToRatio(1) -- 1 = 100% = bottom
    end
    return true
end

function DictQuickLookup:onMenuKeyPress()
    return self.dict_title.left_icon_tap_callback()
end

function DictQuickLookup:onTap(arg, ges_ev)
    if ges_ev.pos:notIntersectWith(self.dict_frame.dimen) then
        self:onClose()
        return true
    end
    if ges_ev.pos:intersectWith(self.dict_title.dimen) and not self.is_wiki then
        self.ui:handleEvent(Event:new("TogglePreferredDict", self.dictionary))
        -- Re-display current result, with title bar updated
        self:changeDictionary(self.dict_index)
        return true
    end
    if ges_ev.pos:intersectWith(self.definition_widget.dimen) then
        -- Allow for changing dict with tap (tap event will be first
        -- processed for scrolling definition by ScrollTextWidget, which
        -- will pop it up for us here when it can't scroll anymore).
        -- This allows for continuous reading of results' definitions with a tap.
        -- Note: During in_definition_search, ScrollWidget returns false, allowing
        --       to use tap to navigate between matches in the current definition.
        if BD.flipIfMirroredUILayout(ges_ev.pos.x < Screen:getWidth()/2) then
            if self.in_definition_search then
                self:findInDefinitionNextOrPreviousPage(-1)
                return true
            end
            self:onReadPrevResult()
        else
            if self.in_definition_search then
                self:findInDefinitionNextOrPreviousPage(1)
                return true
            end
            self:onReadNextResult()
        end
    end
    return true
end

function DictQuickLookup:onClose(no_clear)
    for menu, _ in pairs(self.menu_opened) do
        UIManager:close(menu)
    end
    self.menu_opened = {}

    UIManager:close(self)

    if self._is_temporary_large_window then
        DictQuickLookup.temp_large_window_request = nil
    end

    if self.save_highlight then
        self.highlight:saveHighlight()
        self.highlight:clear()
    else
        if self.highlight and not no_clear then
            -- delay unhighlight of selection, so we can see where we stopped when
            -- back from our journey into dictionary or wikipedia
            local clear_id = self.highlight:getClearId()
            UIManager:scheduleIn(G_defaults:readSetting("DELAY_CLEAR_HIGHLIGHT_S"), function()
                self.highlight:clear(clear_id)
            end)
        end
    end

    if self.dict_close_callback then
        self.dict_close_callback()
    end

    return true
end

function DictQuickLookup:onCloseWithKeys(no_clear)
    if self.in_definition_search then
        self:endFindInDefinition()
        return true
    end
    if self.allow_key_text_selection and self.nt_text_selector_indicator then
        -- If we're in text selection mode, stop it
        self:onStopTextSelectorIndicator(true)
        return true
    end
    self:onClose(no_clear)
    return true
end

function DictQuickLookup:onHoldClose(no_clear)
    -- Pop the windows FILO
    for i = #DictQuickLookup.window_list, 1, -1 do
        local window = DictQuickLookup.window_list[i]
        window:onClose(no_clear)
    end
    return true
end

function DictQuickLookup:onSwipe(arg, ges)
    if ges.pos:intersectWith(self.definition_widget.dimen) then
    -- if we want changeDict to still work with swipe outside window :
    -- or not ges.pos:intersectWith(self.dict_frame.dimen) then
        local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
        if direction == "west" then
            self:onChangeToNextDict()
        elseif direction == "east" then
            self:onChangeToPrevDict()
        else
            if self.refresh_callback then self.refresh_callback() end
            if self.ui.view then
                self.ui.view.footer:maybeUpdateFooter({ "time", "battery", "additional_content" })
            end
            -- trigger a full-screen HQ flashing refresh
            UIManager:setDirty(nil, "full")
            -- a long diagonal swipe may also be used for taking a screenshot,
            -- so let it propagate
            return false
        end
        return true
    end
    -- Let our MovableContainer handle swipe outside of definition
    return self.movable:onMovableSwipe(arg, ges)
end

function DictQuickLookup:onHoldStartText(_, ges)
    -- Forward Hold events not processed by TextBoxWidget event handler
    -- to our MovableContainer
    return self.movable:onMovableHold(_, ges)
end

function DictQuickLookup:onHoldPanText(_, ges)
    -- Forward Hold events not processed by TextBoxWidget event handler
    -- to our MovableContainer
    -- We only forward it if we did forward the Touch
    if self.movable._touch_pre_pan_was_inside then
        return self.movable:onMovableHoldPan(arg, ges)
    end
end

function DictQuickLookup:onHoldReleaseText(_, ges)
    -- Forward Hold events not processed by TextBoxWidget event handler
    -- to our MovableContainer
    return self.movable:onMovableHoldRelease(_, ges)
end

-- These 3 event processors are just used to forward these events
-- to our MovableContainer, under certain conditions, to avoid
-- unwanted moves of the window while we are selecting text in
-- the definition widget.
function DictQuickLookup:onForwardingTouch(arg, ges)
    -- This Touch may be used as the Hold we don't get (for example,
    -- when we start our Hold on the bottom buttons)
    if not ges.pos:intersectWith(self.definition_widget.dimen) then
        return self.movable:onMovableTouch(arg, ges)
    else
        -- Ensure this is unset, so we can use it to not forward HoldPan
        self.movable._touch_pre_pan_was_inside = false
    end
end

function DictQuickLookup:onForwardingPan(arg, ges)
    -- We only forward it if we did forward the Touch or are currently moving
    if self.movable._touch_pre_pan_was_inside or self.movable._moving then
        return self.movable:onMovablePan(arg, ges)
    end
end

function DictQuickLookup:onForwardingPanRelease(arg, ges)
    -- Allow scrolling with the mousewheel
    if ges.from_mousewheel and ges.relative and ges.relative.y then
        if ges.relative.y < 0 then
            if not self.definition_widget[1]:onScrollDown() then
                self:onReadNextResult()
            end
        elseif ges.relative.y > 0 then
            if not self.definition_widget[1]:onScrollUp() then
                self:onReadPrevResult()
            end
        end
        return true
    end
    -- We can forward onMovablePanRelease() does enough checks
    return self.movable:onMovablePanRelease(arg, ges)
end

function DictQuickLookup:findInDefinitionNextOrPreviousPage(direction)
    if not self.in_definition_search then return false end
    local scroll_widget, content_widget = self:_getScrollAndContentWidgets()
    if content_widget and content_widget.findTextNextPage then
        content_widget:findTextNextPage(direction)
        if self.is_html then
            scroll_widget:_updateScrollBar()
            UIManager:setDirty(scroll_widget, function() return "partial", scroll_widget.dimen end)
        else
            scroll_widget:updateScrollBar()
        end
        return true
    end
    return false
end

function DictQuickLookup:endFindInDefinition(content_widget)
    if not content_widget then
        local dummy
        dummy, content_widget = self:_getScrollAndContentWidgets()
    end
    if content_widget and content_widget.clearSearch then
        content_widget:clearSearch(true)
    end
end

function DictQuickLookup:searchInDefinition(text)
    if not text then return end

    local scroll_widget, content_widget = self:_getScrollAndContentWidgets()
    local found = content_widget:findText(text)
    if found then
        self.in_definition_search = true
        scroll_widget:setTapScrollEnabled(false)
        if self.is_html then
            scroll_widget:_updateScrollBar()
            UIManager:setDirty(scroll_widget, function() return "partial", scroll_widget.dimen end)
        else
            scroll_widget:updateScrollBar()
        end
    else
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{
            text = T(_("No matches for '%1' were found."), text),
            timeout = 2,
        })
        if self.in_definition_search then
            self:endFindInDefinition(content_widget)
        end
    end
end

function DictQuickLookup:onLookupInputWord(hint, ev)
    if self.allow_key_text_selection and self.nt_text_selector_indicator then
        self:onStopTextSelectorIndicator(true)
    end
    local key_pressed = ev and ev.key
    if key_pressed and ev.key == " " then
        return self:lookupInputWord()
    end
    -- we want to exclude NT kindles with keyboards, which already do this by magic
    local has_keyboard = Device:hasKeyboard() and not Device:hasSymKey()
    -- Key-event path: open dialog now, then inject key during next tick.
    if has_keyboard and not hint and key_pressed then
        local k = tostring(ev.key)
        local is_shift = ev.modifiers and ev.modifiers.Shift
        local letter = is_shift and k or k:lower()
        self:lookupInputWord()
        UIManager:nextTick(function()
            if self.input_dialog then
                UIManager:sendEvent(Event:new("TextInput", letter))
            end
        end)
        return true
    end
    self:lookupInputWord(hint)
    -- We don't really want to return here, so events can propagate and letters
    -- can be injected into the input dialog. But on a kindle 4, said propagation
    -- will mess with the virtual keyboard, it'll show it when don't want it, and
    -- hide it when we do. So, we return true to avoid that.
    if Device:hasScreenKB() then return true end
end

function DictQuickLookup:lookupInputWord(hint)
    local buttons = {
        {
            {
                text = _("Find in definition"),
                callback = function()
                    local text = self.input_dialog:getInputText()
                    if text ~= "" and not text:match("^%s*$") then
                        UIManager:close(self.input_dialog)
                        self:searchInDefinition(text)
                    end
                end,
            },
            -- 'Search with preset' will be inserted here
        },
        {
            {
                text = _("Translate"),
                callback = function()
                    local text = self.input_dialog:getInputText()
                    if text ~= "" then
                        UIManager:close(self.input_dialog)
                        Translator:showTranslation(text, true)
                    end
                end,
            },
            {
                text = _("Search Wikipedia"),
                is_enter_default = self.is_wiki,
                callback = function()
                    local text = self.input_dialog:getInputText()
                    if text ~= "" then
                        UIManager:close(self.input_dialog)
                        self.is_wiki = true
                        self:lookupWikipedia(false, text, true)
                    end
                end,
            },
        },
        {
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(self.input_dialog)
                end,
            },
            {
                text = _("Search dictionary"),
                is_enter_default = not self.is_wiki,
                callback = function()
                    local text = self.input_dialog:getInputText()
                    if text ~= "" then
                        UIManager:close(self.input_dialog)
                        self.is_wiki = false
                        self.ui:handleEvent(Event:new("LookupWord", text, true))
                    end
                end,
            },
        },
    }
    local preset_names = Presets.getPresets(self.ui.dictionary.preset_obj)
    if preset_names and #preset_names > 0 then
        table.insert(buttons[1], {
            text = _("Search with preset"),
            callback = function()
                local text = self.input_dialog:getInputText()
                if text == "" or text:match("^%s*$") then return end
                local current_dict_state = self.ui.dictionary:buildPreset()
                local button_dialog, dialog_buttons = nil, {} -- CI won't like it if we call it buttons :( so dialog_buttons
                for _, preset_name in ipairs(preset_names) do
                    table.insert(dialog_buttons, {
                        {
                            align = "left",
                            text = preset_name,
                            callback = function()
                                self.ui.dictionary:loadPreset(self.ui.dictionary.preset_obj.presets[preset_name], true)
                                UIManager:close(button_dialog)
                                UIManager:close(self.input_dialog)
                                self.ui:handleEvent(Event:new("LookupWord", text, true, nil, nil, nil,
                                    function()
                                        -- Restore original preset _after_ lookup is complete
                                        self.ui.dictionary:loadPreset(current_dict_state, true)
                                    end
                                ))
                            end
                        }
                    })
                end
                button_dialog = ButtonDialog:new{
                    buttons = dialog_buttons,
                    shrink_unneeded_width = true,
                }
                self.input_dialog:onCloseKeyboard()
                UIManager:show(button_dialog)
            end,
        })
    end
    self.input_dialog = InputDialog:new{
        title = _("Enter a word or phrase to look up"),
        input = hint,
        input_hint = hint,
        buttons = buttons,
    }
    UIManager:show(self.input_dialog)
    self.input_dialog:onShowKeyboard()
end

function DictQuickLookup:lookupWikipedia(get_fullpage, word, is_sane, lang, dict_close_callback)
    if not lang then
        -- Use the language of the current or nearest is_wiki DictQuickLookup.
        -- Otherwise, LookupWikipedia will use wiki_last_language
        for i = #DictQuickLookup.window_list, 1, -1 do
            local window = DictQuickLookup.window_list[i]
            if window.is_wiki and window.lang then
                lang = window.lang
                break
            end
        end
    end
    if not word then
        if get_fullpage then
            -- we use the word of the displayed result's definition, which
            -- is the exact title of the full wikipedia page
            word = self.lookupword
            is_sane = true
        else
            -- we use the original word that was queried
            word = self.word
            is_sane = false
        end
    end
    -- Keep providing self.word_boxes so new windows keep being positioned to not hide it
    self.ui:handleEvent(Event:new("LookupWikipedia", word, is_sane, self.word_boxes, get_fullpage, lang, dict_close_callback))
end

function DictQuickLookup:onShowResultsMenu()
    -- Show one row: "| word | dict |" for each result
    local width = math.floor(self.width * 0.75)
    local right_width = math.floor(width * 0.5)
    local font_size = 18
    local button_dialog
    local buttons = {}
    for idx, result in ipairs(self.results) do
        -- Show in bold the currently displayed result
        local bold = idx == self.dict_index
        local row = {
            {
                text = result.word,
                lang = result.ifo_lang and result.ifo_lang.lang_in or nil,
                font_size = font_size,
                font_bold = bold,
                align = "left",
                callback = function()
                    self.menu_scrolled_offsets["main"] = button_dialog:getScrolledOffset()
                    self.menu_opened[button_dialog] = nil
                    UIManager:close(button_dialog)
                    self:changeDictionary(idx)
                end,
                hold_callback = function()
                    -- Allow doing another lookup with this result word
                    self.ui:handleEvent(Event:new("LookupWord", result.word))
                end,
            },
            {
                text = result.dict,
                lang = result.ifo_lang and result.ifo_lang.lang_out or nil,
                font_size = font_size,
                font_bold = bold,
                width = right_width,
                callback = function()
                    self.menu_scrolled_offsets["main"] = button_dialog:getScrolledOffset()
                    self.menu_opened[button_dialog] = nil
                    UIManager:close(button_dialog)
                    self:changeDictionary(idx)
                end,
            },
        }
        table.insert(buttons, row)
    end
    button_dialog = ButtonDialog:new{
        width = width,
        -- We don't provide shrink_unneeded_width=true as it's ugly with small words
        buttons = buttons,
        anchor = function()
            return self.dict_title.left_button.image.dimen, true -- pop down
        end,
        tap_close_callback = function()
            self.menu_scrolled_offsets["main"] = button_dialog:getScrolledOffset()
            self.menu_opened[button_dialog] = nil
        end
    }
    button_dialog:setScrolledOffset(self.menu_scrolled_offsets["main"])
    self.menu_opened[button_dialog] = true
    UIManager:show(button_dialog)
    return true
end

function DictQuickLookup:showResultsAltMenu()
    -- Alternative listing with long-press:
    -- Show one row: "| dict | word or N results |" for each dictionary returning results
    local dicts = {}
    local dict_results = {}
    for idx, result in ipairs(self.results) do
        local dict = result.dict
        if not dict_results[dict] then
            dict_results[dict] = { idx }
            table.insert(dicts, dict)
        else
            table.insert(dict_results[dict], idx)
        end
    end
    local max_width = math.floor(self.width * 0.75)
    local right_width = math.floor(max_width * 0.25)
    local font_size = 18
    local button_dialog
    local buttons = {}
    for dictnum, dict in ipairs(dicts) do
        local results = dict_results[dict]
        local first_result = self.results[results[1]]
        -- Show in bold only the currently displayed result's dict
        local bold = util.arrayContains(results, self.dict_index)
        local row = {{
            text = dict,
            lang = first_result.ifo_lang and first_result.ifo_lang.lang_out or nil,
            font_size = font_size,
            font_bold = bold,
            align = "left",
            callback = function()
                self.menu_scrolled_offsets["alt"] = button_dialog:getScrolledOffset()
                self.menu_opened[button_dialog] = nil
                UIManager:close(button_dialog)
                self:changeDictionary(results[1])
            end,
        }}
        -- Right button
        local button_id = "button"..dictnum
        local text, lang, avoid_text_truncation, is_single_result, hold_callback
        if #results == 1 then
            -- Show the headword, possibly truncated (otherwise, long words
            -- would get displayed in a really small font size).
            -- If truncated, we'll show it full in a popup
            text = first_result.word
            lang = first_result.ifo_lang and first_result.ifo_lang.lang_in or nil
            avoid_text_truncation = false
            is_single_result = true
            hold_callback = function()
                -- Allow doing another lookup with this result word
                self.ui:handleEvent(Event:new("LookupWord", first_result.word))
            end
        else
            text = T(_("%1 results"), #results)
        end
        local callback = function()
            local source_button = button_dialog:getButtonById(button_id)
            if is_single_result and not source_button.label_widget:isTruncated() then
                -- Not truncated: jump directly to the result
                self.menu_scrolled_offsets["alt"] = button_dialog:getScrolledOffset()
                self.menu_opened[button_dialog] = nil
                UIManager:close(button_dialog)
                self:changeDictionary(results[1])
                return
            end
            local button_dialog2
            local buttons2 = {}
            local lang2 = first_result.ifo_lang and first_result.ifo_lang.lang_in or nil -- same for all results
            for res=1, #results do
                table.insert(buttons2, {{
                    text = self.results[results[res]].word,
                    lang = lang2,
                    font_size = font_size,
                    font_bold = results[res] == self.dict_index,
                    callback = function()
                        self.menu_scrolled_offsets["alt_sub"..dictnum] = button_dialog2:getScrolledOffset()
                        self.menu_opened[button_dialog2] = nil
                        UIManager:close(button_dialog2)
                        self.menu_scrolled_offsets["alt"] = button_dialog:getScrolledOffset()
                        self.menu_opened[button_dialog] = nil
                        UIManager:close(button_dialog)
                        self:changeDictionary(results[res])
                    end,
                    hold_callback = function()
                        -- Allow doing another lookup with this result word
                        self.ui:handleEvent(Event:new("LookupWord", self.results[results[res]].word))
                    end,
                }})
            end
            button_dialog2 = ButtonDialog:new{
                width = right_width*2, -- larger, to have room for long words
                buttons = buttons2,
                anchor = function()
                    return source_button.dimen, true -- pop down
                end,
                tap_close_callback = function()
                    self.menu_scrolled_offsets["alt_sub"..dictnum] = button_dialog2:getScrolledOffset()
                    self.menu_opened[button_dialog2] = nil
                end
            }
            button_dialog2:setScrolledOffset(self.menu_scrolled_offsets["alt_sub"..dictnum])
            self.menu_opened[button_dialog2] = true
            UIManager:show(button_dialog2)
        end
        table.insert(row, {
            text = text,
            lang = lang,
            avoid_text_truncation = avoid_text_truncation,
            font_size = font_size,
            font_bold = bold,
            width = right_width,
            callback = callback,
            hold_callback = hold_callback,
            id = button_id,
        })
        table.insert(buttons, row)
    end
    button_dialog = ButtonDialog:new{
        width = max_width,
        shrink_unneeded_width = true,
        buttons = buttons,
        anchor = function()
            return self.dict_title.left_button.image.dimen, true -- pop down
        end,
        tap_close_callback = function()
            self.menu_scrolled_offsets["alt"] = button_dialog:getScrolledOffset()
            self.menu_opened[button_dialog] = nil
        end
    }
    button_dialog:setScrolledOffset(self.menu_scrolled_offsets["alt"])
    self.menu_opened[button_dialog] = true
    UIManager:show(button_dialog)
end

function DictQuickLookup:showWikiResultsMenu()
    -- Show one row with each result's article title
    local max_width = math.floor(self.width * 0.75)
    local font_size = 18
    local button_dialog
    local buttons = {}
    for idx, result in ipairs(self.results) do
        local bold = idx == self.dict_index
        local row = {{
            text = result.word,
            lang = result.lang,
            font_size = font_size,
            font_bold = bold,
            align = "left",
            callback = function()
                self.menu_scrolled_offsets["wiki"] = button_dialog:getScrolledOffset()
                self.menu_opened[button_dialog] = nil
                UIManager:close(button_dialog)
                self:changeDictionary(idx)
            end,
            hold_callback = function()
                -- Allow doing another lookup with this result title
                self:lookupWikipedia(false, result.word)
            end,
        }}
        table.insert(buttons, row)
    end
    button_dialog = ButtonDialog:new{
        width = max_width,
        shrink_unneeded_width = true,
        buttons = buttons,
        -- We requested 30 results, so we will probably be scrolling.
        -- If we do, ensure we use these values (they will all make full pages
        -- if we get 30 results), depending on what the screen height allows.
        rows_per_page = { 15, 10, 6 },
        anchor = function()
            return self.dict_title.left_button.image.dimen, true -- pop down
        end,
        tap_close_callback = function()
            self.menu_scrolled_offsets["wiki"] = button_dialog:getScrolledOffset()
            self.menu_opened[button_dialog] = nil
        end
    }
    button_dialog:setScrolledOffset(self.menu_scrolled_offsets["wiki"])
    self.menu_opened[button_dialog] = true
    UIManager:show(button_dialog)
end

function DictQuickLookup:showWikiFullOtherLangsMenu()
    -- Show one row for each article available in other languages
    local max_width = math.floor(self.width * 0.75)
    local font_size = 18
    local button_dialog
    local buttons = {}
    local lang_links = self.results[1].lang_links or {}
    -- We'll show the articles in the wikipedia languages set by the user first (and in bold)
    local user_wiki_languages = {}
    for _, lang in ipairs(self.wiki_languages) do
        user_wiki_languages[lang] = true
    end
    local nb_user_lang_links = 0
    for i=1, #lang_links do
        if user_wiki_languages[lang_links[i].lang] then
            nb_user_lang_links = nb_user_lang_links + 1
            table.insert(lang_links, nb_user_lang_links, table.remove(lang_links, i))
        end
    end
    for idx, lang_link in ipairs(lang_links) do
        local lang, page = lang_link.lang, lang_link["*"]
        local bold = idx <= nb_user_lang_links
        local row = {{
            text = T("%1: %2", lang_link.lang, lang_link["*"]),
            lang = lang,
            font_size = font_size,
            font_bold = bold,
            align = "left",
            callback = function()
                -- As the new article will be displayed in a new window, keep the
                -- popup menu opened so we get to it when done to try another lang
                self:lookupWikipedia(true, page, true, lang)
            end,
        }}
        table.insert(buttons, row)
    end
    if #lang_links == 0 then
        local row = {{
            text = C_("Wikipedia", "No article in any other language"),
            font_size = font_size,
            font_bold = false,
            align = "left",
        }}
        table.insert(buttons, row)
    end
    button_dialog = ButtonDialog:new{
        width = max_width,
        shrink_unneeded_width = true,
        buttons = buttons,
        anchor = function()
            return self.dict_title.left_button.image.dimen, true -- pop down
        end,
        tap_close_callback = function()
            self.menu_scrolled_offsets["wikifull"] = button_dialog:getScrolledOffset()
            self.menu_opened[button_dialog] = nil
        end
    }
    button_dialog:setScrolledOffset(self.menu_scrolled_offsets["wikifull"])
    self.menu_opened[button_dialog] = true
    UIManager:show(button_dialog)
end

function DictQuickLookup:clearDictionaryHighlight()
    if self.shw_widget then
        self.shw_widget.htmlbox_widget:scheduleClearHighlightAndRedraw()
    elseif self.stw_widget then
        self.stw_widget.text_widget:scheduleClearHighlightAndRedraw()
    end
end

--[[
This function initializes and displays a text selection indicator in the dictionary quick lookup widget.
    1. Suspends focus management and key events in the button table during text selection
    2. Saves and clears the current focus position (FocusManager)
    3. Creates the indicator and updates the UI to show it on-screen
@return boolean Returns true if the indicator was successfully started, false otherwise (e.g. if there are no words)
]]
function DictQuickLookup:onStartTextSelectorIndicator()
    if not self.definition_widget then return false end -- not yet set up
    if self.nt_text_selector_indicator then return false end -- already started
    -- Create rect with coordinates relative to the content area
    local rect = self._previous_indicator_pos
    if not rect then
        rect = Geom:new()
        rect.x = math.floor((self.content_width - rect.w) / 2)
        rect.y = math.floor((self.definition_height - rect.h) / 2)
        rect.w = Size.item.height_default
        rect.h = rect.w
    end
    self.nt_text_selector_indicator = rect
    self._text_selection_started = false
    if not self:_snapTextSelectorToWord() then -- nothing to select
        self.nt_text_selector_indicator = nil
        return false
    end
    -- Suspend focus management from button_table instance to prevent the d-pad
    -- and press keys from moving focus during text selection.
    self.button_table.movement_allowed = { x = false, y = false }
    -- Also, temporarily disable key_events during text selection.
    self.button_table.key_events_enabled = false
    -- Save current focused-item position before un-focusing it.
    self._save_focused_item = nil
    if self.button_table:getFocusItem() then
        self._save_focused_item = {
            x = self.button_table.selected.x,
            y = self.button_table.selected.y
        }
        -- it's complicated, but we need two rounds of refocusing in order to clear up the existing focus
        local FocusManager = require("ui/widget/focusmanager")
        self.button_table:moveFocusTo(1, 1)
        self.button_table:moveFocusTo(1, 1, FocusManager.NOT_FOCUS)
    end
    -- Mark the entire definition widget area as dirty to ensure the indicator is drawn
    UIManager:setDirty(self, function() return "ui", self.definition_widget.dimen end)
    return true
end

--[[
Stops the text selector indicator and restores normal UI behavior.
@param need_clear_selection boolean Whether to clear dictionary highlights after stopping selector
@return boolean Returns true if indicator was stopped, false if no indicator existed
]]
function DictQuickLookup:onStopTextSelectorIndicator(need_clear_selection)
    if not self.nt_text_selector_indicator then return false end
    -- resume focus manager's normal operation
    self.button_table.movement_allowed = { x = true, y = true }
    -- and re-enable key_events
    self.button_table.key_events_enabled = true
    -- Restore previous focus if it was saved
    if self._save_focused_item then
        self.button_table:moveFocusTo(self._save_focused_item.x, self._save_focused_item.y)
        self._save_focused_item = nil
    end
    local rect = self.nt_text_selector_indicator
    self._previous_indicator_pos = rect
    self._text_selection_started = false
    self.nt_text_selector_indicator = nil
    self._text_selector_word = nil
    self._text_selector_lines = nil
    self._text_selector_widget = nil
    self._text_selector_view = nil
    -- Mark definition widget area as dirty for clean re-draw
    UIManager:setDirty(self, function() return "ui", self.definition_widget.dimen end)
    if need_clear_selection then self:clearDictionaryHighlight() end
    return true
end

--[[
This function controls the positioning and movement of the text selection indicator,
including both normal and quick movement modes. It goes from word to word horizontally,
and from line to line vertically, among the words in view.
@param args {table} Array containing movement parameters:
    - dx {number} Horizontal movement delta
    - dy {number} Vertical movement delta
    - quick_move {boolean} Whether to use quick movement mode
@return {boolean} Returns true if movement was handled, false if text widget or
                 indicator is not available
]]
function DictQuickLookup:onMoveTextSelectorIndicator(args)
    if not (self.text_widget and self.nt_text_selector_indicator) then return false end
    local dx, dy, quick_move = unpack(args)
    self:_moveTextSelectorByWord(dx, dy, quick_move)
    return true
end

--[[
@details This function manages the text selection process and subsequent actions:
    - Initiates text selection on first press
    - On second press (when selection is complete):
        * Processes the selection
        * Handles Wikipedia/Dictionary lookup
]]
function DictQuickLookup:onTextSelectorPress()
    if not self.nt_text_selector_indicator then return false end
    local _, selection_widget = self:_getScrollAndContentWidgets()
    if not selection_widget then self:onStopTextSelectorIndicator() return end
    self:_checkTextSelectorView()
    if self:_stopIfNoWordSelected() then return true end
    if not self._text_selection_started then
        -- start text selection on first press
        self._text_selection_started = true
        local cursor = self._text_selector_word
        cursor.start_line, cursor.start_word = cursor.line, cursor.word
        cursor.is_empty = false
        self:_updateWordSelection()
        return true
    end
    -- second press,
    -- process the hold release event which finalizes text selection
    local selected_text
    selection_widget:onHoldReleaseText(
        function(text) selected_text = text end,
        self:_createTextSelectionGesture("hold_release")
    )
    self:lookupDictionaryOrWikipedia(selected_text, false)
    self:onStopTextSelectorIndicator()
    return true
end

function DictQuickLookup:onTextSelectorModifierPress()
    if not self.nt_text_selector_indicator then return false end
    local _, selection_widget = self:_getScrollAndContentWidgets()
    if not selection_widget then return false end
    self:_checkTextSelectorView()
    if self:_stopIfNoWordSelected() then return true end
    -- If we have an active text selection (started via onTextSelectorPress), Mod+Press switches domain (Dict <-> Wiki)
    if self._text_selection_started then
        local selected_text
        selection_widget:onHoldReleaseText(
            function(text) selected_text = text end,
            self:_createTextSelectionGesture("hold_release")
        )
        self:lookupDictionaryOrWikipedia(selected_text, true) -- switch_domain, "i'm master of my domain" ¯\_(ツ)_/¯
        self:onStopTextSelectorIndicator()
        return true
    end
    -- Otherwise, just treat it as a tap, as we want to be able to follow links in HTML dictionaries.
    local ges = self:_createTextSelectionGesture("tap")
    -- HtmlBoxWidget handles links, if we find one, we stop here
    if selection_widget.onTapText and selection_widget:onTapText(nil, ges) then
        self:onStopTextSelectorIndicator()
    end
    -- We explicitly do NOT fallback to self:onTap here, onTap would trigger a Next/Prev result.
    return true
end

-- I-beam: a bold vertical bar, with short serifs at both ends (as in ReaderKeySelection).
local IBEAM_BAR_W = math.ceil(Size.border.thick * 1.5)
local IBEAM_SERIF_W = math.max(1, math.floor(Size.border.thick / 2))
local IBEAM_SERIF_H = Size.border.thick

-- Same as ReaderKeySelection:useIBeam()
function DictQuickLookup:_useIBeam()
    return G_reader_settings:isTrue("highlight_non_touch_ibeam")
end

function DictQuickLookup:_paintTextSelectorIndicator(bb)
    if not self.nt_text_selector_indicator then return end
    self:_checkTextSelectorView()
    local cursor = self._text_selector_word
    if not cursor then return end -- showing another result, with no words
    -- Words are relative to the content widget: the scroll bar is on its left in mirrored UIs.
    local x, y = self._text_selector_widget.dimen.x, self._text_selector_widget.dimen.y
    if not self:_useIBeam() then
        -- Draw indicator - use crosshairs style
        local rect = self.nt_text_selector_indicator
        bb:paintRect(rect.x + x, rect.y + y + rect.h/2 - 1, rect.w, 2, Blitbuffer.COLOR_BLACK)
        bb:paintRect(rect.x + x + rect.w/2 - 1, rect.y + y, 2, rect.h, Blitbuffer.COLOR_BLACK)
        return
    end
    -- Draw it before the word, or after it if it ends the selection.
    local line = self._text_selector_lines[cursor.line]
    local word = line[cursor.word]
    local is_rtl = line[1].x > line[#line].x
    local at_end = self._text_selection_started and not cursor.is_empty and self:_compareToSelectionStart() >= 0
    local bar_x = at_end ~= is_rtl and math.ceil(word.x + word.w) or math.floor(word.x) - IBEAM_BAR_W
    bar_x = x + bar_x
    local top, height = y + math.floor(word.y), math.ceil(word.h)
    bb:paintRect(bar_x, top, IBEAM_BAR_W, height, Blitbuffer.COLOR_BLACK)
    for _, serif_y in ipairs{ top, top + height - IBEAM_SERIF_H } do
        bb:paintRect(bar_x - IBEAM_SERIF_W, serif_y, IBEAM_BAR_W + 2 * IBEAM_SERIF_W, IBEAM_SERIF_H, Blitbuffer.COLOR_BLACK)
    end
end

-- Puts the indicator on the nearest word. Returns false if there is none.
function DictQuickLookup:_snapTextSelectorToWord()
    self._text_selector_word = nil
    self._text_selector_lines = nil
    local _, content_widget = self:_getScrollAndContentWidgets()
    self._text_selector_widget = content_widget
    self._text_selector_view = content_widget and (content_widget.virtual_line_num or content_widget.page_number)
    local lines = content_widget and content_widget:getWordRects()
    if not lines or #lines == 0 then return false end
    local rect = self.nt_text_selector_indicator
    local x, y = rect.x + rect.w / 2, rect.y + rect.h / 2
    local best, best_dist
    for i, line in ipairs(lines) do
        for j, word in ipairs(line) do
            local dist = (word.x + word.w / 2 - x)^2 + (word.y + word.h / 2 - y)^2
            if not best_dist or dist < best_dist then
                best, best_dist = { line = i, word = j }, dist
            end
        end
    end
    self._text_selector_lines = lines
    self:_setTextSelectorWord(best)
    return true
end

-- When showing another result, or after scrolling, the words we know are not there anymore.
function DictQuickLookup:_checkTextSelectorView()
    local _, content_widget = self:_getScrollAndContentWidgets()
    if not content_widget then return end
    if content_widget ~= self._text_selector_widget
            or self._text_selector_view ~= (content_widget.virtual_line_num or content_widget.page_number) then
        self._text_selection_started = false
        self:_snapTextSelectorToWord()
    end
end

function DictQuickLookup:_setTextSelectorWord(cursor)
    self._text_selector_word = cursor
    local word = self._text_selector_lines[cursor.line][cursor.word]
    local rect = self.nt_text_selector_indicator:copy()
    rect.x = word.x + word.w / 2 - rect.w / 2
    rect.y = word.y + word.h / 2 - rect.h / 2
    self.nt_text_selector_indicator = rect
end

-- Negative if the indicator is before the word the selection was started on, 0 if on it, else positive.
function DictQuickLookup:_compareToSelectionStart()
    local cursor = self._text_selector_word
    if cursor.line ~= cursor.start_line then
        return cursor.line - cursor.start_line
    end
    return cursor.word - cursor.start_word
end

function DictQuickLookup:_moveTextSelectorByWord(dx, dy, quick_move)
    self:_checkTextSelectorView()
    if not self._text_selector_word then return end
    local lines = self._text_selector_lines
    local cursor = self._text_selector_word
    if dy ~= 0 then
        -- Remember x, so going through a short line doesn't make us drift.
        local word = lines[cursor.line][cursor.word]
        cursor.anchor_x = cursor.anchor_x or word.x + word.w / 2
        local min_distance = quick_move and self.definition_height / 4 or 0
        local new_line = cursor.line
        while lines[new_line + dy] do
            new_line = new_line + dy
            if math.abs(lines[new_line][1].y - word.y) >= min_distance then break end
        end
        if new_line == cursor.line then return end
        cursor.line = new_line
        cursor.is_empty = false
        local best_gap
        for i, w in ipairs(lines[new_line]) do
            local gap = math.max(w.x - cursor.anchor_x, cursor.anchor_x - (w.x + w.w), 0)
            if not best_gap or gap < best_gap then
                cursor.word, best_gap = i, gap
            end
        end
    else
        cursor.anchor_x = nil
        for _ = 1, quick_move and 4 or 1 do
            local line = lines[cursor.line]
            local step = line[1].x > line[#line].x and -dx or dx
            local can_unselect = self._text_selection_started and self:_useIBeam()
            local on_start = can_unselect and self:_compareToSelectionStart() == 0
            if on_start and cursor.is_empty and step > 0 then
                cursor.is_empty = false -- select the first word
            elseif on_start and not cursor.is_empty and step < 0 then
                cursor.is_empty = true -- unselect it
            else
                local is_wrapping = false
                if line[cursor.word + step] then
                    cursor.word = cursor.word + step
                elseif Device:hasFewKeys() and dx > 0 then
                    -- 'Left' doesn't move the indicator on these: go back to the start of this line.
                    cursor.word = step > 0 and 1 or #line
                    is_wrapping = true
                elseif not quick_move and lines[cursor.line + step] then
                    cursor.line = cursor.line + step
                    cursor.word = step > 0 and 1 or #lines[cursor.line]
                else
                    break
                end
                -- Coming back from before the first word: we're at its start.
                cursor.is_empty = can_unselect and step > 0 and not is_wrapping
                    and self:_compareToSelectionStart() == 0
            end
        end
    end
    self:_setTextSelectorWord(cursor)
    if self._text_selection_started then
        self:_updateWordSelection()
    end
    UIManager:setDirty(self, function() return "ui", self.definition_widget.dimen end)
end

-- With an I-beam, the word the selection was started on is included when selecting forward, but not backward.
function DictQuickLookup:_updateWordSelection()
    local _, content_widget = self:_getScrollAndContentWidgets()
    local cursor = self._text_selector_word
    if cursor.is_empty then
        if content_widget:clearHighlight() then
            content_widget:redrawHighlight()
        end
        return
    end
    local lines = self._text_selector_lines
    local line, word = cursor.start_line, cursor.start_word
    if self:_useIBeam() and self:_compareToSelectionStart() < 0 then
        word = word - 1
        if word < 1 then
            line = line - 1
            word = #lines[line]
        end
    end
    content_widget:onHoldStartText(nil, self:_createTextSelectionGesture("hold", lines[line][word]))
    content_widget:onHoldPanText(nil, self:_createTextSelectionGesture("hold_pan"))
end

-- Nothing to act on if we went back to where the selection was started from, or if there are no words.
function DictQuickLookup:_stopIfNoWordSelected()
    local cursor = self._text_selector_word
    if not cursor or (self._text_selection_started and cursor.is_empty) then
        return self:onStopTextSelectorIndicator(true)
    end
end

function DictQuickLookup:onStartOrMoveTextSelectorIndicator(args)
    if not self.nt_text_selector_indicator then
        self:onStartTextSelectorIndicator()
        if self.in_definition_search then
            local _, content_widget = self:_getScrollAndContentWidgets()
            content_widget:clearSearch(true)
        end
    else
        self:onMoveTextSelectorIndicator(args)
    end
    return true
end

function DictQuickLookup:onFindInTextOrMoveSelectorIndicator(args)
    if self.in_definition_search then
        local direction = unpack(args)
        self:findInDefinitionNextOrPreviousPage(direction)
    else
        self:onMoveTextSelectorIndicator(args)
    end
    return true
end

function DictQuickLookup:lookupDictionaryOrWikipedia(selected_text, switch_domain)
    if not selected_text then return false end
    local new_dict_close_callback = function() self:clearDictionaryHighlight() end
    local use_wiki = self.is_wiki
    if switch_domain then use_wiki = not use_wiki end
    if use_wiki then
        self:lookupWikipedia(false, selected_text, nil, nil, new_dict_close_callback)
    else
        self.ui:handleEvent(Event:new("LookupWord", selected_text, nil, nil, nil, nil, new_dict_close_callback))
    end
    return true
end

-- helper function to get scroll widget and inner widget (htmlbox or text) based on current dictionary type
function DictQuickLookup:_getScrollAndContentWidgets()
    local scroll_widget = self.is_html and self.shw_widget or self.stw_widget
    if not scroll_widget then return nil, nil end
    local content_widget = scroll_widget.htmlbox_widget or scroll_widget.text_widget
    return scroll_widget, content_widget
end

-- word_rect: the word to point at, defaults to where the indicator is
function DictQuickLookup:_createTextSelectionGesture(gesture, word_rect)
    local cursor = self._text_selector_word
    if not word_rect then
        word_rect = self._text_selector_lines[cursor.line][cursor.word]
    end
    local point = word_rect:copy()
    -- Use the content widget abs position to ensure we account for container padding and a mirrored scroll bar
    -- (Stay away from the end of the word, as this may select what follows.)
    point.x = point.x + math.min(1, point.w / 2) + self._text_selector_widget.dimen.x
    point.y = point.y + point.h / 2 + self._text_selector_widget.dimen.y
    point.w = 0
    point.h = 0
    return {
        ges = gesture,
        pos = point,
        time = time.realtime(),
    }
end

return DictQuickLookup
