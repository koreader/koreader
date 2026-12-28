local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local DoubleSpinWidget = require("ui/widget/doublespinwidget")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local ReaderHighlight = require("apps/reader/modules/readerhighlight")
local Size = require("ui/size")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local Screen = Device.screen
local N_ = _.ngettext
local T = ffiUtil.template

-- see https://www.lua.org/gems/sample.pdf for Lua Performance Tips
-- GC Optimisations
local math_abs = math.abs
local math_max = math.max
local math_min = math.min
local math_floor = math.floor

-- Minimal overlay that draws the I-beam or crosshairs without touching the document
-- render layer. Captures the page as its background on first paint, then
-- restores only the previous indicator region before drawing the new one.
local IndicatorOverlay = InputContainer:extend{
    parent_ui = nil,
    handleEvent = true,
    indicator_rect = nil,
    is_ibeam       = false, -- draw an I-beam instead of crosshairs
    _prev_rect     = nil,
    _saved_bb      = nil,
    covers_fullscreen = false,
}

local function getIndicatorSaveRect(rect, max_w, max_h)
    if not rect then return nil end
    local save_r = rect:copy()
    local bt2 = math_floor(Size.border.thick / 2)
    save_r.x = math_floor(save_r.x - bt2)
    save_r.y = math_floor(save_r.y - bt2)
    save_r.w = save_r.w + Size.border.thick * 2
    save_r.h = save_r.h + Size.border.thick * 2
    save_r = save_r:intersect(Geom:new{ x = 0, y = 0, w = max_w, h = max_h })
    if not save_r or save_r.w <= 0 or save_r.h <= 0 then
        return nil
    end
    return save_r
end

-- Returns the area covering both rects, and each of them (nil if off screen), with their padding.
local function getIndicatorDirtyRect(old_rect, new_rect, max_w, max_h)
    local old_save = getIndicatorSaveRect(old_rect, max_w, max_h)
    local new_save = getIndicatorSaveRect(new_rect, max_w, max_h)
    if old_save and new_save then
        return Geom.boundingBox({ old_save, new_save }), old_save, new_save
    end
    return old_save or new_save, old_save, new_save
end

function IndicatorOverlay:freeSavedBB()
    if self._saved_bb then
        self._saved_bb:free()
        self._saved_bb = nil
    end
    self._prev_rect = nil
end

function IndicatorOverlay:handleEvent(event)
    if not event or not event.handler then return false end
    -- Only forward input events that would otherwise be swallowed by us, being
    -- the topmost layer. Broadcast events reach parent_ui directly via UIManager.
    local input_events = {
        onKeyPress = true,
        onKeyRepeat = true,
        onKeyRelease = true,
        onGesture = true,
        onPan = true, -- mouse wheel pan via sendEvent
    }
    if input_events[event.handler] and self.parent_ui then
        return self.parent_ui:handleEvent(event)
    end
    return false
end

function IndicatorOverlay:drawCrosshairs(bb, rect)
    if not rect then return end
    bb:invertRect(
        rect.x,
        math.floor(rect.y + rect.h / 2 - Size.border.thick / 2),
        rect.w,
        Size.border.thick
    )
    bb:invertRect(
        math.floor(rect.x + rect.w / 2 - Size.border.thick / 2),
        rect.y,
        Size.border.thick,
        rect.h
    )
end

-- I-beam text cursor: a bold vertical bar, with short serifs at both ends.
local IBEAM_BAR_W = math.ceil(Size.border.thick * 1.5)
local IBEAM_SERIF_W = math_max(1, math_floor(Size.border.thick / 2))
local IBEAM_SERIF_H = Size.border.thick

function IndicatorOverlay:drawIBeam(bb, rect)
    local bar_x = rect.x + IBEAM_SERIF_W
    bb:invertRect(bar_x, rect.y, IBEAM_BAR_W, rect.h)
    for _, serif_y in ipairs{ rect.y, rect.y + rect.h - IBEAM_SERIF_H } do
        bb:invertRect(rect.x, serif_y, IBEAM_SERIF_W, IBEAM_SERIF_H)
        bb:invertRect(bar_x + IBEAM_BAR_W, serif_y, IBEAM_SERIF_W, IBEAM_SERIF_H)
    end
end

function IndicatorOverlay:getSize()
    return self.dimen or Screen:getSize()
end

function IndicatorOverlay:paintTo(bb, x, y, is_dirty)
    -- If is_dirty is nil, the parent ReaderUI painted over us with new content.
    -- The background we saved is now invalid, so we clear it.
    if is_dirty == nil then
        self:freeSavedBB()
    end

    -- Restore previous unblemished page background
    if self._prev_rect and self._saved_bb then
        local r = self._prev_rect
        bb:blitFrom(self._saved_bb, r.x, r.y, 0, 0, r.w, r.h)
    end

    if self.indicator_rect then
        local r = self.indicator_rect
        local save_r = getIndicatorSaveRect(r, bb:getWidth(), bb:getHeight())
        if save_r and self.dimen then
            save_r = save_r:intersect(self.dimen)
        end
        if not save_r or save_r.w <= 0 or save_r.h <= 0 then
            self._prev_rect = nil
            return
        end

        -- Resize the saved Blitbuffer if necessary
        if not self._saved_bb or self._saved_bb:getWidth() < save_r.w or self._saved_bb:getHeight() < save_r.h then
            self:freeSavedBB()
            self._saved_bb = Blitbuffer.new(save_r.w, save_r.h, bb:getType())
        end

        -- Copy clean background from screen
        self._saved_bb:blitFrom(bb, 0, 0, save_r.x, save_r.y, save_r.w, save_r.h)

        -- Draw the indicator natively overriding the background
        if self.is_ibeam then
            self:drawIBeam(bb, self.indicator_rect)
        else
            self:drawCrosshairs(bb, self.indicator_rect)
        end
        self._prev_rect = save_r
    else
        self._prev_rect = nil
    end
end

local ReaderKeySelection = InputContainer:extend{}

function ReaderKeySelection:init()
    if Device:isTouchDevice() and not Device:hasDPad() then
        return
    end
    self:registerKeyEvents()
    self.screen_w = Screen:getWidth()
    self.screen_h = Screen:getHeight()
    self._previous_indicator_word = nil
    self._start_indicator_highlight = false
    self._current_indicator_pos = nil
    self._previous_indicator_pos = nil
    self._vertical_move_anchor_x = nil
    self._last_move_was_vertical = false
    self._edge_dx = nil
    self._edge_dy = nil
    self._last_move_was_quick_move = nil
    self.mirroredUI = BD.mirroredUILayout()
    if self.ui.postInitCallback then
        -- Register as part of ReaderUI:init().
        self.ui:registerPostInitCallback(function()
            self.ui.menu:registerToMainMenu(self)
            self._registered_to_menu = true
        end)
    elseif not self._registered_to_menu then
        -- A keyboard was connected after init. Register to the menu directly.
        self.ui.menu:registerToMainMenu(self)
        self._registered_to_menu = true
    end
end

function ReaderKeySelection:onSetDimensions(dimen)
    self.screen_w, self.screen_h = dimen.w, dimen.h
    if self._indicator_overlay then
        local overlay_rect = getIndicatorSaveRect(self._indicator_overlay.indicator_rect or self._current_indicator_pos, dimen.w, dimen.h)
        self._indicator_overlay.dimen = overlay_rect or Geom:new{ x = 0, y = 0, w = dimen.w, h = dimen.h }
        self._indicator_overlay:freeSavedBB()
    end
end

function ReaderKeySelection:registerKeyEvents()
    if Device:hasDPad() then
        self.key_events.StopHighlightIndicator  = { { Device.input.group.Back }, args = true } -- true: clear highlight selection
        local event = Device:useDPadAsActionKeys() and "StartOrMoveHighlightIndicator" or "MoveHighlightIndicator"
        self.key_events.UpHighlightIndicator    = { { "Up" },    event = event, args = {0, -1} }
        self.key_events.DownHighlightIndicator  = { { "Down" },  event = event, args = {0, 1} }
        -- let hasFewKeys device move the indicator left
        self.key_events.LeftHighlightIndicator  = { { "Left" },  event = "MoveHighlightIndicator", args = {-1, 0} }
        self.key_events.RightHighlightIndicator = { { "Right" }, event = "MoveHighlightIndicator", args = {1, 0} }
        self.key_events.HighlightPress          = { { "Press" } }
    end
    if Device:hasScreenKB() or Device:hasKeyboard() then
        local modifier = Device:hasScreenKB() and "ScreenKB" or "Shift"
        -- Used for text selection with dpad/keys
        local QUICK_INDICATOR_MOVE = true
        self.key_events.QuickUpHighlightIndicator    = { { modifier, "Up" },    event = "MoveHighlightIndicator", args = {0, -1, QUICK_INDICATOR_MOVE} }
        self.key_events.QuickDownHighlightIndicator  = { { modifier, "Down" },  event = "MoveHighlightIndicator", args = {0, 1, QUICK_INDICATOR_MOVE} }
        self.key_events.QuickLeftHighlightIndicator  = { { modifier, "Left" },  event = "MoveHighlightIndicator", args = {-1, 0, QUICK_INDICATOR_MOVE} }
        self.key_events.QuickRightHighlightIndicator = { { modifier, "Right" }, event = "MoveHighlightIndicator", args = {1, 0, QUICK_INDICATOR_MOVE} }
        self.key_events.HighlightModifierPress       = { { modifier, "Press" } }
        -- startHighlightIndicator (H) is handled by hotkeys.koplugin
    end
end
ReaderKeySelection.onRegisterDPadEvents = ReaderKeySelection.registerKeyEvents

function ReaderKeySelection:onPhysicalKeyboardConnected()
    self:stopHighlightIndicator(true)
    self:init()
end

function ReaderKeySelection:onPhysicalKeyboardDisconnected()
    -- A dropped connection leaves the overlay up and
    -- unreachable even on further connections.
    self:stopHighlightIndicator(true)
    InputContainer.onPhysicalKeyboardDisconnected(self)
end

function ReaderKeySelection:addToMainMenu(menu_items)
    if not Device:useDPadAsActionKeys() and not Device:isTouchDevice() then
        menu_items.start_content_selection = {
            text = _("Start text selection"),
            callback = function()
                self:onStartHighlightIndicator()
            end,
        }
    end
    local ibeam_item = {
        text = _("Select text with an I-beam"),
        help_text = _("When enabled, an I-beam is shown at the start or end of the current word when selecting text with the directional keys, in documents and in the dictionary window. When going back past the word the selection was started on, this word is not selected anymore.\n\nWhen disabled, crosshairs are shown on the word instead, and the word the selection was started on is always selected."),
        checked_func = function()
            return self:useIBeam()
        end,
        enabled_func = function()
            return not self.view.highlight.disabled
        end,
        callback = function()
            G_reader_settings:flipNilOrFalse("highlight_non_touch_ibeam")
        end,
    }
    -- We allow the user to select the rate at which the content selection tool moves
    -- through the screen. Keep local refs so isTouchDevice() can reuse them below.
    local crosshairs_speed_item = {
        text_func = function()
            local reader_speed = G_reader_settings:readSetting("highlight_non_touch_factor") or 4
            local dict_speed = G_reader_settings:readSetting("highlight_non_touch_factor_dict") or 3
            return T(_("Crosshairs speed (reader/dict): %1 / %2"), reader_speed, dict_speed)
        end,
        callback = function(touchmenu_instance)
            local reader_speed = G_reader_settings:readSetting("highlight_non_touch_factor") or 4
            local dict_speed = G_reader_settings:readSetting("highlight_non_touch_factor_dict") or 3
            local double_spin_widget = DoubleSpinWidget:new{
                left_text = _("Reader") .. " PDF/DjVu",
                left_value = reader_speed,
                left_min = 0.25,
                left_max = 5,
                left_default = 4,
                left_precision = "%.2f",
                left_step = 0.25,
                left_hold_step = 0.05,
                right_text = _("Dictionary"),
                right_value = dict_speed,
                right_min = 0.25,
                right_max = 5,
                right_default = 3,
                right_precision = "%.2f",
                right_step = 0.25,
                right_hold_step = 0.05,
                title_text = _("Crosshairs speed"),
                info_text = _("Select a decimal value from 0.25 to 5. A smaller value increases the travel distance of the crosshairs per keystroke. Font size and this value are inversely correlated, meaning a smaller font size requires a larger value and vice versa."),
                callback = function(left_value, right_value)
                    G_reader_settings:saveSetting("highlight_non_touch_factor", left_value)
                    G_reader_settings:saveSetting("highlight_non_touch_factor_dict", right_value)
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end
            }
            UIManager:show(double_spin_widget)
        end,
    }
    local crosshairs_speedup_item = {
        text = _("Increase crosshairs speed on consecutive keystrokes"),
        checked_func = function()
            return G_reader_settings:nilOrTrue("highlight_non_touch_spedup")
        end,
        enabled_func = function()
            return not self.view.highlight.disabled and not self.ui.rolling
        end,
        callback = function()
            G_reader_settings:flipNilOrTrue("highlight_non_touch_spedup")
        end,
    }
    local crosshairs_interval_item = {
        text_func = function()
            local highlight_non_touch_interval = G_reader_settings:readSetting("highlight_non_touch_interval") or 1
            return T(N_("Interval for crosshairs speed increase: 1 second", "Interval for crosshairs speed increase: %1 seconds", highlight_non_touch_interval), highlight_non_touch_interval)
        end,
        separator = true, -- needed as this is not the last item, readerlink adds another one
        enabled_func = function()
            return not self.ui.rolling and not self.view.highlight.disabled and G_reader_settings:nilOrTrue("highlight_non_touch_spedup")
        end,
        callback = function(touchmenu_instance)
            local curr_val = G_reader_settings:readSetting("highlight_non_touch_interval") or 1
            local spin_widget = SpinWidget:new{
                value = curr_val,
                value_min = 0.1,
                value_max = 1,
                precision = "%.1f",
                value_step = 0.1,
                default_value = 1,
                title_text = _("Time interval"),
                info_text = _("Select a decimal value up to 1 second. This defines the time period within which multiple keystrokes will trigger an increase in the crosshairs speed."),
                callback = function(spin)
                    G_reader_settings:saveSetting("highlight_non_touch_interval", spin.value)
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end
            }
            UIManager:show(spin_widget)
        end,
    }

    local text_label = _("Text selection tools")

    if Device:isTouchDevice() then
        -- Dictionary/multi-word selection is already available under taps_and_gestures
        -- on touch devices, so we only need to surface the indicator settings here.
        menu_items.selection_text = {
            text = text_label,
            sub_item_table = {
                ibeam_item,
                crosshairs_speed_item,
                crosshairs_speedup_item,
                crosshairs_interval_item,
            }
        }
        return true
    end

    local dict_mode_item = {
        text = _("Fast dictionary mode (single word selection)"),
        help_text = _("When enabled, pressing 'Down' will trigger fast dictionary mode while 'Up' will call regular text selection mode.")
            .. "\n\n" .. _("Fast dictionary mode skips multi-word selection and opens the dictionary immediately on any single word selection."),
        checked_func = function()
            return self:dictionaryModeActive() and self:directDictSearchActive()
        end,
        enabled_func = function()
            return not self.view.highlight.disabled and self:directDictSearchActive()
        end,
        callback = function()
            G_reader_settings:flipNilOrFalse("highlight_non_touch_dict_mode")
        end,
        separator = true,
    }

    if menu_items.long_press then
        table.insert(menu_items.long_press.sub_item_table, ibeam_item)
        table.insert(menu_items.long_press.sub_item_table, crosshairs_speed_item)
        table.insert(menu_items.long_press.sub_item_table, crosshairs_speedup_item)
        table.insert(menu_items.long_press.sub_item_table, crosshairs_interval_item)
        -- Dictionary on single word selection won't be alone
        menu_items.long_press.sub_item_table[1].separator = false
        local long_press_action = ReaderHighlight.long_press_action
        -- long_press settings are under the taps_and_gestures menu, which is not available for non-touch devices
        -- Surface long_press settings, and change its label, making it much more meaningful for non-touch device users.
        menu_items.selection_text = {
            text = text_label,
            sub_item_table = {
                menu_items.long_press.sub_item_table[1], -- Dictionary on single word selection
                dict_mode_item,
                {
                    text_func = function()
                        local multi_word = G_reader_settings:readSetting("default_highlight_action")
                        for __, v in ipairs(long_press_action) do
                            if v[2] == multi_word then
                                return T(_("Multi-word selection: %1"), v[1]:lower())
                            end
                        end
                    end,
                    sub_item_table = { table.unpack(menu_items.long_press.sub_item_table, 2, #long_press_action + 1) }
                }
            }
        }
        local post_long_press_action_index = #menu_items.selection_text.sub_item_table + #long_press_action -- index after long_press_action
        -- Copy remaining items (anything after long_press_action) directly to selection_text's sub_item_table
        for i = post_long_press_action_index, #menu_items.long_press.sub_item_table do
            table.insert(menu_items.selection_text.sub_item_table, menu_items.long_press.sub_item_table[i])
        end
        menu_items.long_press = nil
    end
end

-- for dispatcher and hotkeys
function ReaderKeySelection:onStartHighlightIndicator()
    return self:startHighlightIndicator()
end

function ReaderKeySelection:onStopHighlightIndicator(need_clear_selection)
    return self:stopHighlightIndicator(need_clear_selection)
end

function ReaderKeySelection:onHighlightPress(skip_tap_check)
    return self:highlightPress(skip_tap_check)
end

function ReaderKeySelection:onHighlightModifierPress()
    return self:highlightModifierPress()
end

function ReaderKeySelection:onMoveHighlightIndicator(args)
    return self:moveHighlightIndicator(args)
end

function ReaderKeySelection:onStartOrMoveHighlightIndicator(args)
    if not self._current_indicator_pos then
        -- If dict mode is enabled, 'Down' (dy=1) calls fast_dict_mode, 'Up' (dy=-1) is regular text selection.
        if self:dictionaryModeActive() and self:directDictSearchActive() then
            local _, dy = unpack(args)
            self._fast_dict_mode = dy == 1
        end
        self:startHighlightIndicator()
    else
        self:moveHighlightIndicator(args)
    end
    return true
end

function ReaderKeySelection:onCloseDocument()
    -- The document (self.ui.document) is about to go away, shred all our evidence ;)
    self:clearFlashHighlight()
    self._previous_indicator_pos = nil
    self:_resetIndicatorState()
end

function ReaderKeySelection:isActive()
    return self._current_indicator_pos ~= nil
end

function ReaderKeySelection:directDictSearchActive()
    return G_reader_settings:nilOrFalse("highlight_action_on_single_word") or G_reader_settings:readSetting("default_highlight_action") == "dictionary"
end

function ReaderKeySelection:dictionaryModeActive()
    return G_reader_settings:isTrue("highlight_non_touch_dict_mode")
end

-- Whether to show an I-beam instead of crosshairs. As it is at the start or end of a word, and not on it, the
-- word the selection was started on can be unselected by going back before it. With crosshairs, it can't.
function ReaderKeySelection:useIBeam()
    return G_reader_settings:isTrue("highlight_non_touch_ibeam")
end

function ReaderKeySelection:clearOverlay()
    if not self._indicator_overlay then return end
    self._indicator_overlay:freeSavedBB()
end

function ReaderKeySelection:clearFlashHighlight()
    if not self._flashing_nearest_word then return end
    self.ui.highlight:clear()
    self:clearOverlay()
    self._flashing_nearest_word = nil
end

function ReaderKeySelection:startHighlightIndicator()
    -- disable long-press icon (poke-ball), as it is triggered constantly due
    -- to NT devices needing a workaround for text selection to work.
    self.ui.highlight:disableLongHoldReachedAction()
    if self.view.visible_area and not self._current_indicator_pos then
        local rect = self._previous_indicator_pos
        -- set start position to centre of page
        if not rect then
            rect = Geom:new()
            rect.x = self.view.visible_area.w * 0.5
            rect.y = self.view.visible_area.h * 0.5
            rect.w = Size.item.height_default
            rect.h = rect.w
        end
        local ibeam_rect
        if self.ui.paging then
            local lines = self:_getPagingLines()
            local line_idx, word_idx = self:_getPagingWordAtRect(lines, rect)
            if line_idx then
                rect = self:_getPagingWordRect(lines, line_idx, word_idx, rect)
                ibeam_rect = self:_getPagingIBeamRect(lines[line_idx], lines[line_idx].words[word_idx])
            end
        end

        -- Compute padded saved region (match paintTo padding)
        local max_w = self.screen_w or Screen:getWidth()
        local max_h = self.screen_h or Screen:getHeight()
        local save_r = getIndicatorSaveRect(rect, max_w, max_h)
        -- Fallback to minimal rect if intersection collapsed
        if not save_r then
            save_r = Geom:new{ x = math.floor(rect.x), y = math.floor(rect.y), w = rect.w, h = rect.h }
        end
        self:_beginIndicator(rect, save_r)
        if self.ui.paging then
            self._last_indicator_move_args = {dx = 0, dy = 0, distance = 0, time = time:now()}
            self:_setIndicatorRect(rect, ibeam_rect)
            return true
        end
        local center_x = rect.x + rect.w * 0.5
        local center_y = rect.y + rect.h * 0.5
        self.invert_ui_layout = self.view:shouldInvertBiDiLayoutMirroring()
        local nearest_word = self:_getNearestWordFromScreenPoint(center_x, center_y)
        if nearest_word then
            self:_setIndicatorToWord(nearest_word)
            -- Flash nearest_word in case the indicator is hard to find.
            local anchor_x, anchor_y = self:_getWordAnchorCoordinates(nearest_word)
            if self.ui.highlight:highlightWordAtCoordinates(anchor_x, anchor_y) then
                self._flashing_nearest_word = true
                UIManager:scheduleIn(G_defaults:readSetting("DELAY_CLEAR_HIGHLIGHT_S"), function()
                    self:clearFlashHighlight()
                end)
            end
        else
            self:stopHighlightIndicator()
        end
        return true
    end
    return false
end

function ReaderKeySelection:_beginIndicator(rect, save_r)
    -- The only place _current_indicator_pos and _indicator_overlay are created together,
    -- the same way _resetIndicatorState is the only place they're torn down together.
    self._current_indicator_pos = rect
    self._indicator_overlay = IndicatorOverlay:new{
        dimen = Geom:new{ x = save_r.x, y = save_r.y, w = save_r.w, h = save_r.h },
        parent_ui = self.ui,
    }
    UIManager:show(self._indicator_overlay)
end

-- Resets the fields that must never be allowed to outlive the word/position they were
-- computed against. Shared by stopHighlightIndicator and onCloseDocument teardown.
function ReaderKeySelection:_resetIndicatorState()
    self._current_indicator_pos = nil
    self._previous_indicator_word = nil
    self._vertical_move_anchor_x = nil
    self._last_move_was_vertical = false
    self._start_indicator_highlight = false
    self._edge_dx, self._edge_dy = nil, nil
    self._last_move_was_quick_move = nil
    self._fast_dict_mode = nil
    self._paging_lines, self._paging_lines_key = nil, nil
    if self._indicator_overlay then
        self._indicator_overlay:freeSavedBB()
        UIManager:close(self._indicator_overlay)
        self._indicator_overlay = nil
    end
end

function ReaderKeySelection:stopHighlightIndicator(need_clear_selection)
    if not self._current_indicator_pos then return false end
    self.ui.highlight:restoreLongHoldReachedAction()
    -- If we're in select mode and user presses back, end the selection
    if self.ui.highlight.select_mode and self.ui.highlight.highlight_idx then
        self.ui.highlight.select_mode = false
        if self.ui.annotation.annotations[self.ui.highlight.highlight_idx].is_tmp then
            self.ui.highlight:deleteHighlight(self.ui.highlight.highlight_idx) -- temporary highlight, delete it
        else
            UIManager:setDirty(self.dialog, "ui", self.view.flipping:getRefreshRegion())
        end
        self.ui.highlight.highlight_idx = nil
    end
    local rect = self._indicator_overlay and self._indicator_overlay.indicator_rect or self._current_indicator_pos
    rect = getIndicatorSaveRect(rect, self.screen_w, self.screen_h) or rect
    self._previous_indicator_pos = self._current_indicator_pos
    self:_resetIndicatorState()
    self._last_indicator_move_args = nil
    UIManager:setDirty(self.dialog, "ui", rect)
    if need_clear_selection then
        self.ui.highlight:clear()
    end
    return true
end

function ReaderKeySelection:highlightPress(skip_tap_check)
    if not self._current_indicator_pos then return false end
    self:clearFlashHighlight() -- delay may not have cleared it yet
    if self._start_indicator_highlight then
        if self._selection_empty then -- back to where we started from: nothing to act on
            self:stopHighlightIndicator(true)
            return true
        end
        self.ui.highlight:onHoldRelease(nil, self:_createHighlightGesture("hold_release"))
        self:stopHighlightIndicator()
        return true
    end
    -- Check if we're in select mode (or extending an existing highlight)
    local in_select_mode = self.ui.highlight.select_mode and self.ui.highlight.highlight_idx
    if in_select_mode or self._fast_dict_mode then
        self.ui.highlight:onHold(nil, self:_createHighlightGesture("hold"))
        self.ui.highlight:onHoldRelease(nil, self:_createHighlightGesture("hold_release"))
        self:stopHighlightIndicator()
        return true
    end
    if not skip_tap_check then
        -- Follow link if there's one at the current indicator position
        if self.ui.link and self.ui.link:onTap(nil, self:_createHighlightGesture("tap")) then
            self:stopHighlightIndicator()
            return true
        end
        -- Attempt to open an existing highlight
        if self.ui.highlight:onTap(nil, self:_createHighlightGesture("tap")) then
            self:stopHighlightIndicator(true) -- need_clear_selection=true
            return true
        end
    end
    -- no existing highlight at current indicator position: start hold
    self._start_indicator_highlight = true
    self._selection_start = nil
    self._selection_empty = false
    self._edge_dx, self._edge_dy = nil, nil -- at the edge or not, the first word can be unselected
    self.ui.highlight:onHold(nil, self:_createHighlightGesture("hold"))
    if self.ui.paging and self.ui.highlight.hold_pos then
        -- Move the I-beam to the end of the word that has just been selected.
        local lines = self:_getPagingLines()
        local line_idx, word_idx = self:_getPagingWordAtRect(lines, self._current_indicator_pos)
        if line_idx then
            local line, word = lines[line_idx], lines[line_idx].words[word_idx]
            if self:useIBeam() then
                self._selection_start = { page = line.page, line_no = line.line_no, word_no = word.word_no }
            end
            self:_setIndicatorRect(self._current_indicator_pos, self:_getPagingIBeamRect(line, word))
            self:clearOverlay() -- the saved background doesn't have the selection
        end
    elseif self.ui.rolling and self.ui.highlight.hold_pos and self._previous_indicator_word and self:useIBeam() then
        self._selection_start = { word = self._previous_indicator_word }
        self:_setIndicatorToWord(self._previous_indicator_word, false, true)
        self:clearOverlay()
    end
    return true
end

function ReaderKeySelection:highlightModifierPress()
    if not self._current_indicator_pos then return false end -- let event propagate to hotkeys
    self:clearFlashHighlight() -- delay may not have cleared it yet
    if not self._start_indicator_highlight then
        self:highlightPress(true)
        return true -- don't trigger hotkeys during text selection
    end
    if self._selection_empty then
        self:stopHighlightIndicator(true)
        return true
    end
    -- Simulate very long-long press by setting the long hold flag. This will trigger the long-press dialog.
    self.ui.highlight:setLongHoldReached(true)
    self.ui.highlight:onHoldRelease(nil, self:_createHighlightGesture("hold_release"))
    self.ui.highlight:setLongHoldReached(false)
    self:stopHighlightIndicator()
    return true
end

function ReaderKeySelection:moveHighlightIndicator(args)
    if not (self.view.visible_area and self._current_indicator_pos) then return false end
    if not self.ui.document then return false end -- document was closed out from under a queued key event
    self:clearFlashHighlight() -- delay may not have cleared it yet
    local dx, dy, quick_move = unpack(args)
    if dx == self._edge_dx and dy == self._edge_dy and self._last_move_was_quick_move == quick_move then
        -- don't waste resources trying to move in a direction that we know is blocked
        -- Note: the self._last_move_was_quick_move == quick_move is important because we don't
        --       want a quick_move (which does not wrap around) to block a legitimate wrap around.
        logger.dbg("ReaderKeySelection: Previous boundary hit in this direction, skipping move attempt.")
        return true
    end
    local moved = false

    if self.ui.paging then
        moved = self:_moveIndicatorByWordPaging(dx, dy, quick_move)
        if moved == nil then -- no text on this page
            self._selection_empty = false
            moved = self:_moveIndicatorFreeFormPaging(dx, dy, quick_move)
        end
        if moved and self._start_indicator_highlight then
            if self._selection_empty then
                self.ui.highlight:clearSelectedText()
                self:clearOverlay()
            else
                self.ui.highlight:onHoldPan(nil, self:_createHighlightGesture("hold_pan"))
            end
        end
        return true
    end

    local is_vertical_move = dx == 0 and dy ~= 0
    self._last_move_was_quick_move = quick_move
    local current_word = self._previous_indicator_word
    logger.dbg("ReaderKeySelection: Current cached word:", current_word and current_word.word or "nil", "| dx:", dx, "| dy:", dy, "| quick_move:", quick_move)
    if not current_word then
        current_word = self:_getCurrentIndicatorWord(dx, dy)
    end

    if is_vertical_move then
        if not self._last_move_was_vertical or not self._vertical_move_anchor_x then
            -- remember x coordinate so subsequent vertical moves can try to stay in the same horizontal "band"
            self._vertical_move_anchor_x = self._current_indicator_pos.x + self._current_indicator_pos.w * 0.5
        end
        if current_word and current_word.pos0 then
            if quick_move then
                local _, current_anchor_y = self:_getWordAnchorCoordinates(current_word)
                local target_y = current_anchor_y + (self.view.visible_area.h * (1/5) * dy)
                if target_y < 0 then
                    target_y = 0
                elseif target_y > self.view.visible_area.h then
                    target_y = self.view.visible_area.h
                end
                local nearest_vertical_word = self:_getQuickVerticalWordRolling(
                    self._vertical_move_anchor_x,
                    target_y,
                    dy,
                    current_word,
                    current_anchor_y
                )
                if nearest_vertical_word then
                    moved = self:_setIndicatorToWord(nearest_vertical_word)
                else -- Keep moving in the requested direction if no target-band word was found.
                    moved = self:_moveIndicatorCreDoc(current_word, 0, dy, 1, false, self._vertical_move_anchor_x)
                end
                if moved and self._edge_dx and self._edge_dy then
                    self._edge_dx, self._edge_dy = nil, nil
                end
            else -- Always move line-by-line vertically in rolling mode.
                moved = self:_moveIndicatorCreDoc(current_word, 0, dy, 1, false, self._vertical_move_anchor_x)
            end
        end -- if current_word
        self._last_move_was_vertical = true
    else
        self._vertical_move_anchor_x = nil
        self._last_move_was_vertical = false
        if current_word and current_word.pos0 then
            local steps = quick_move and 4 or 1
            local no_wrap_horizontal = quick_move and dx ~= 0
            if not quick_move and self:_toggleSelectionStartRolling(current_word, dx) then
                moved = true
            else
                if not quick_move and self:useIBeam() and self:_isSplitHyphenatedWord(current_word) then
                    -- The I-beam is at the start or end of the whole word: don't stop on its other half.
                    current_word.is_split_fragment = self:_isForwardMove(dx) and "tail" or "head"
                end
                moved = self:_moveIndicatorCreDoc(current_word, dx, dy, steps, no_wrap_horizontal)
            end
        end
    end

    if moved and self._start_indicator_highlight then
        if self._selection_empty then
            self.ui.highlight:clearSelectedText()
            self:clearOverlay()
        else
            self:_updateSelectionStartRolling()
            self.ui.highlight:onHoldPan(nil, self:_createHighlightGesture("hold_pan"))
        end
    end
    return true
end

function ReaderKeySelection:pageTurnDuringSelection()
    self:clearFlashHighlight() -- delay may not have cleared it yet
    self._edge_dx, self._edge_dy = nil, nil
    self._previous_indicator_word = nil
    self._selection_start = nil
    if self._selection_empty then -- nothing to continue on the new page
        self._selection_empty = false
        self._start_indicator_highlight = false
        self.ui.highlight:clear()
    end
    local last_pos = self._current_indicator_pos
    if self._indicator_overlay then
        local old_dirty = getIndicatorSaveRect(last_pos, self.screen_w, self.screen_h)
        self._indicator_overlay:freeSavedBB()
        self._indicator_overlay.indicator_rect = nil
        if old_dirty then
            UIManager:setDirty(self.dialog, "ui", old_dirty)
        end
    end
    local target_x = last_pos.x + last_pos.w * 0.5
    local target_y = last_pos.y + last_pos.h * 0.5

    local new_word = self:_getNearestWordFromScreenPoint(target_x, target_y)
    if new_word then
        self:_setIndicatorToWord(new_word)
        if not self.ui.highlight.select_mode and self._start_indicator_highlight then
            self.ui.highlight:startSelection()
            -- we don't want to HoldPan during moveHighlightIndicator, a following Press
            -- key should close the startSelection loop though.
            self._start_indicator_highlight = nil -- breaks the `if moved and self._ then`
        end
    else
        self:stopHighlightIndicator(true)
    end
end

function ReaderKeySelection:_isSingleWord(word)
    if not word or not word.word then return false end
    local trimmed_word = word.word:match("^%s*(.-)%s*$") or word.word
    if trimmed_word:match("%s") then
        return false
    end
    return true
end

function ReaderKeySelection:_isSplitHyphenatedWord(word)
    if not word or not word.pos0 or not word.pos1 then return false end
    -- A single hyphenated word does not contain spaces in the middle.
    if not self:_isSingleWord(word) then
        return false
    end
    -- Avoid pulling crengine layout data twice if we've already cached it for this word
    if word.segments then
        return #word.segments > 1 and word.segments[1].y ~= word.segments[#word.segments].y
    end
    local segments = self.ui.document:getScreenBoxesFromPositions(word.pos0, word.pos1, true)
    if not segments or #segments == 0 then return false end
    -- Cache the segments directly onto the word object for downstream geometry targeting
    word.segments = segments
    -- A word is deterministically split across a line break if it returns multiple
    -- fragment boxes that exist on completely different vertical coordinates.
    local is_split = #segments > 1 and segments[1].y ~= segments[#segments].y
    if is_split then
        logger.dbg("ReaderKeySelection: Deterministic split word detected:", word.word)
    end
    return is_split
end

-- X-based head/tail logic that manages RTL layout translation
function ReaderKeySelection:_resolveSplitWordFromX(word, x_pos)
    if not self:_isSplitHyphenatedWord(word) then
        return word, word.sbox.y
    end
    local head_box = word.segments[1]
    local tail_box = word.segments[#word.segments]

    local right_half = x_pos > (word.sbox.x + word.sbox.w * 0.5)
    -- LTR: Right side is the end of line 1 (head). RTL: Right side is the start of line 2 (tail).
    local is_head
    if self.mirroredUI then
        is_head = not right_half
    else
        is_head = right_half
    end
    if self.invert_ui_layout then
        is_head = not is_head
    end
    if is_head then
        word.is_split_fragment = "head"
        return word, head_box.y
    else
        word.is_split_fragment = "tail"
        return word, tail_box.y
    end
end

function ReaderKeySelection:_moveIndicatorCreDoc(current_word, dx, dy, steps, no_wrap_horizontal, preferred_center_x)
    local target_word = current_word
    local did_move = false
    local lock_line_center_y
    local lock_line_tolerance

    if no_wrap_horizontal and dx ~= 0 then
        local _, cy = self:_getWordAnchorCoordinates(current_word)
        lock_line_center_y = self._current_indicator_pos and (self._current_indicator_pos.y + self._current_indicator_pos.h * 0.5) or cy

        local line_h = Size.item.height_default
        if current_word.sbox and not self:_isSplitHyphenatedWord(current_word) then
            line_h = current_word.sbox.h
        end
        lock_line_tolerance = math_max(1, line_h * 0.5)
    end

    for _ = 1, steps do
        local step_word
        if dx ~= 0 then
            local drop_off_head = dx > 0
            local drop_off_tail = dx < 0
            if self.mirroredUI then
                drop_off_head, drop_off_tail = drop_off_tail, drop_off_head
            end
            -- Pre-emptive wrap guard: If we are on a split fragment edge and no_wrap is true,
            -- stepping "off" the edge is a guaranteed line wrap.
            if no_wrap_horizontal and target_word.is_split_fragment then
                if (drop_off_head and target_word.is_split_fragment == "head") or
                   (drop_off_tail and target_word.is_split_fragment == "tail") then
                    logger.dbg("ReaderKeySelection: Semantic wrap prevented on split word edge.")
                    break -- Terminate wrap before mutating state
                end
            end

            step_word = self:_getAdjacentWordRolling(target_word, dx, lock_line_center_y, lock_line_tolerance)
            -- The engine's logical traversal will happily wrap to the next physical line at the margins.
            -- Because _getAdjacentWordRolling relies on these logical XPointer jumps, we must enforce
            -- a strict physical boundary check after the word is found.
            -- If the Y-coordinate of the new word drifts vertically outside our locked horizontal band,
            -- it means a line wrap occurred. If horizontal wrapping is forbidden, we abort the move.
            if step_word and no_wrap_horizontal and step_word ~= target_word then
                local _, next_cy = self:_getWordAnchorCoordinates(step_word)
                if math_abs(next_cy - lock_line_center_y) > lock_line_tolerance then
                    break
                end
            end
        else
            step_word = self:_getAdjacentLineWordRolling(target_word, dy, preferred_center_x)
        end

        if not step_word then
            -- Set the edge cache: We've hit a physical or logical wall.
            self._edge_dx, self._edge_dy = dx, dy
            break
        end
        self._edge_dx, self._edge_dy = nil, nil
        target_word = step_word
        did_move = true
    end

    if did_move then
        -- Coming back from before the first selected word: we're at its start.
        local is_before_start = dx ~= 0 and self:_isForwardMove(dx)
        self:_setIndicatorToWord(target_word, is_before_start, dx ~= 0 and not no_wrap_horizontal)
    end
    return did_move
end

-- Whether moving in this direction goes forward in the text.
function ReaderKeySelection:_isForwardMove(dx)
    local is_forward = dx > 0
    if self.mirroredUI then
        is_forward = not is_forward
    end
    if self.invert_ui_layout then
        is_forward = not is_forward
    end
    return is_forward
end

-- Same as _compareToSelectionStart(), for EPUB and the like.
function ReaderKeySelection:_compareToSelectionStartRolling(word)
    local start = self._start_indicator_highlight and self._selection_start and self._selection_start.word
    if not start or not word.pos0 then return end
    local doc = self.ui.document
    local order = doc:compareXPointers(start.pos0, word.pos0)
    -- The same word may have been found with slightly different limits: check for overlaps.
    if order == 1 then
        return start.pos1 and doc:compareXPointers(word.pos0, start.pos1) == 1 and 0 or 1
    elseif order == -1 then
        return word.pos1 and doc:compareXPointers(start.pos0, word.pos1) == 1 and 0 or -1
    end
    return 0
end

-- Selects or unselects the word the selection was started on, when moving over it.
function ReaderKeySelection:_toggleSelectionStartRolling(word, dx)
    if self:_compareToSelectionStartRolling(word) ~= 0 then return false end
    if self._selection_empty ~= self:_isForwardMove(dx) then return false end
    self._edge_dx, self._edge_dy = nil, nil
    self:_setIndicatorToWord(word, not self._selection_empty, true)
    return true
end

-- Same as _updateSelectionStart(), for EPUB and the like.
function ReaderKeySelection:_updateSelectionStartRolling()
    local word = self._previous_indicator_word
    local pos = word and self:_compareToSelectionStartRolling(word)
    if not pos then return end
    local start = self._selection_start.word
    local box = start.segments and start.segments[1] or start.sbox
    if pos < 0 then
        local doc = self.ui.document
        local prev_xp = doc:getPrevVisibleWordStart(start.pos0)
        local prev_end_xp = prev_xp and doc:isXPointerInCurrentPage(prev_xp) and doc:getNextVisibleWordEnd(prev_xp)
        local boxes = prev_end_xp and doc:getScreenBoxesFromPositions(prev_xp, prev_end_xp, true)
        box = boxes and boxes[1] or box
    end
    self.ui.highlight:moveSelectionStart({ x = box.x + box.w * 0.5, y = box.y + box.h * 0.5 })
end

-- is_before_start: if this is the word the selection was started on, whether we're at its start (nothing is
-- selected) or at its end.
-- is_whole_word: if hyphenated, don't stay on the half we got to, but go to the start or end of the word.
function ReaderKeySelection:_setIndicatorToWord(word, is_before_start, is_whole_word)
    if not word or not word.sbox then return false end
    local ibeam_rect
    if self:useIBeam() then
        self:_getWordAnchorCoordinates(word) -- have it decide which half we're on, if not known yet
        local pos = self:_compareToSelectionStartRolling(word)
        self._selection_empty = pos == 0 and is_before_start or false
        local at_end = pos ~= nil and pos >= 0 and not self._selection_empty
        if is_whole_word and word.is_split_fragment then
            word.is_split_fragment = at_end and "tail" or "head"
        end
        local box = word.sbox
        if word.is_split_fragment and word.segments then
            box = word.segments[word.is_split_fragment == "head" and 1 or #word.segments]
        end
        local is_rtl = not self:_isForwardMove(1)
        ibeam_rect = self:_getIBeamRect(box.x, box.x + box.w, box.y, box.y + box.h, at_end ~= is_rtl)
    end
    local rect = self._current_indicator_pos:copy()
    local anchor_x, anchor_y, is_split = self:_getWordAnchorCoordinates(word)
    rect.x = is_split and anchor_x or (anchor_x - rect.w * 0.5)
    rect.y = anchor_y - rect.h * 0.5
    self:_setIndicatorRect(rect, ibeam_rect)
    self._previous_indicator_word = word
    return true
end

-- rect is where we are pointing at, and where crosshairs are drawn; ibeam_rect is where to draw an I-beam.
function ReaderKeySelection:_setIndicatorRect(rect, ibeam_rect)
    if not self._indicator_overlay then
        -- Should be unreachable: _current_indicator_pos and _indicator_overlay are only
        -- ever created together (_beginIndicator) or torn down together (_resetIndicatorState).
        -- Bail before mutating state if that invariant has somehow broken.
        logger.warn("ReaderKeySelection: _setIndicatorRect called with no overlay - indicator state is out of sync.")
        return
    end
    if not self:useIBeam() then
        ibeam_rect = nil
    end
    local old_rect = self._indicator_overlay.indicator_rect
    self._current_indicator_pos = rect
    logger.dbg("ReaderKeySelection: _setIndicatorRect: dirtying overlay, rect=", rect)
    self._indicator_overlay.is_ibeam = ibeam_rect ~= nil
    self._indicator_overlay.indicator_rect = ibeam_rect or rect
    local dirty, old_dirty, new_dirty = getIndicatorDirtyRect(old_rect, ibeam_rect or rect, self.screen_w, self.screen_h)
    if dirty then
        self._indicator_overlay.dimen = dirty
        -- Don't refresh what's in between (UIManager merges these if they overlap).
        if old_dirty then
            UIManager:setDirty(self._indicator_overlay, "fast", old_dirty)
        end
        if new_dirty then
            UIManager:setDirty(self._indicator_overlay, "fast", new_dirty)
        end
    else
        UIManager:setDirty(self._indicator_overlay, "fast", rect)
    end
end

function ReaderKeySelection:_getWordAnchorCoordinates(word)
    if not word or not word.sbox then
        return nil, nil, false
    end
    local sbox = word.sbox
    -- Fallback for when the word hasn't been flagged yet
    if not word.is_split_fragment and self:_isSplitHyphenatedWord(word) then
        -- Infer fragment from the indicator position.
        if self._current_indicator_pos and word.segments and #word.segments > 1 then
            local indicator_cy = self._current_indicator_pos.y + self._current_indicator_pos.h * 0.5
            local head_box = word.segments[1]
            local tail_box = word.segments[#word.segments]
            local midpoint_y = (head_box.y + tail_box.y + tail_box.h) * 0.5
            if indicator_cy <= midpoint_y then
                word.is_split_fragment = "head"
            else
                word.is_split_fragment = "tail"
            end
        end
    end
    if word.is_split_fragment then
        local head_is_left = self.mirroredUI
        if self.invert_ui_layout then
            head_is_left = not head_is_left
        end
        -- Grab the width of the crosshairs so we can tuck it inside the bounding box
        local ind_w = self._current_indicator_pos and self._current_indicator_pos.w or 0
        if word.is_split_fragment == "head" and word.segments then
            -- Target the physical box of the head fragment
            local head_box = word.segments[1]
            local x = head_is_left and head_box.x or (head_box.x + head_box.w - ind_w)
            local y = head_box.y + head_box.h * 0.5
            return x, y, true
        elseif word.is_split_fragment == "tail" and word.segments then
            -- Target the physical box of the tail fragment
            local tail_box = word.segments[#word.segments]
            local x = head_is_left and (tail_box.x + tail_box.w - ind_w) or tail_box.x
            local y = tail_box.y + tail_box.h * 0.5
            return x, y, true
        end
    end
    return sbox.x + sbox.w * 0.5, sbox.y + sbox.h * 0.5, false
end

function ReaderKeySelection:_getWordFromScreenPoint(screen_x, screen_y, dx, dy)
    local probe = {}
    if screen_x >= 0 and screen_x <= self.view.visible_area.w and screen_y >= 0 and screen_y <= self.view.visible_area.h then
        probe.x = screen_x
        probe.y = screen_y
        local pos = self.view:screenToPageTransform(probe)
        local word = self.ui.document:getWordFromPosition(pos, true)
        if word and word.sbox then
            return word
        end
    end
    if (dx == nil or dx == 0) and (dy == nil or dy == 0) then return nil end

    local step = math_max(4, math_floor(Size.item.height_default * 0.5))
    local max_distance = math_max(self.view.visible_area.w, self.view.visible_area.h)

    for dist = step, max_distance, step do
        local px = screen_x + dx * dist
        local py = screen_y + dy * dist
        if px >= 0 and px <= self.view.visible_area.w and py >= 0 and py <= self.view.visible_area.h then
            probe.x = px
            probe.y = py
            local pos = self.view:screenToPageTransform(probe)
            local word = self.ui.document:getWordFromPosition(pos, true)
            if word and word.sbox then return word end
        end
    end
end

function ReaderKeySelection:_getNearestWordFromScreenPoint(screen_x, screen_y)
    local probe = { x = screen_x, y = screen_y }
    local pos = self.view:screenToPageTransform(probe)
    local doc = self.ui.document
    if not doc then return nil end -- document was closed out from under a queued key event

    local origin_word = doc:getWordFromPosition(pos, true)
    if origin_word and origin_word.sbox then
        logger.dbg("ReaderKeySelection: Exact word found at position:", origin_word.word)
        if self:_isSingleWord(origin_word) then
            return origin_word
        end
    end
    -- No exact word found, perform a ripple search for the nearest word
    local nearest_word = doc:getNearestWordAndBoxFromPosition(pos, 0) -- 0 means DIR_ANY, search the entire page
    if nearest_word and nearest_word.sbox then
        logger.dbg("ReaderKeySelection: No word at exact position. Nearest word is:", nearest_word.word)
        return nearest_word
    end
    logger.dbg("ReaderKeySelection: No word found in current page.")
    return nil
end

function ReaderKeySelection:_getCurrentIndicatorWord(dx, dy)
    local center_x = self._current_indicator_pos.x + self._current_indicator_pos.w * 0.5
    local center_y = self._current_indicator_pos.y + self._current_indicator_pos.h * 0.5
    local word = self:_getWordFromScreenPoint(center_x, center_y, dx, dy)

    -- State Recovery: Re-stamp the mega-box based on the indicator's physical position
    if word and word.sbox and not word.is_split_fragment then
        if self:_isSplitHyphenatedWord(word) then
            local midpoint_y = word.sbox.y + (word.sbox.h * 0.5)
            -- Y-coordinates are absolute, universally bypassing RTL rules
            if center_y < midpoint_y then
                word.is_split_fragment = "head"
                logger.dbg("ReaderKeySelection: State recovered -> Head")
            else
                word.is_split_fragment = "tail"
                logger.dbg("ReaderKeySelection: State recovered -> Tail")
            end
        end
    end
    self._previous_indicator_word = word
    return word
end

function ReaderKeySelection:_getQuickVerticalWordRolling(anchor_x, target_y, dy, exclude_word, current_anchor_y)
    local doc = self.ui.document
    if not doc then return nil end -- document was closed out from under a queued key event
    -- Prevent wrapping off the current page.
    local safe_y = math_max(self.view.visible_area.y, math_min(target_y, self.view.visible_area.y + self.view.visible_area.h))

    local probe = { x = anchor_x, y = safe_y }
    -- let Crengine's native fuzzy search do the work
    local candidate = doc:getWordFromPosition(probe, true)

    if not candidate or not candidate.sbox then
        logger.dbg("ReaderKeySelection: Quick move failed - no word found at target.")
        return nil
    end

    if exclude_word and exclude_word.pos0 and candidate.pos0 == exclude_word.pos0 then
        logger.dbg("ReaderKeySelection: Quick move rejected - hit origin word.")
        return nil
    end

    local candidate_sy
    candidate, candidate_sy = self:_resolveSplitWordFromX(candidate, anchor_x)

    local line_tol = (exclude_word and exclude_word.sbox) and math_max(1, exclude_word.sbox.h * 0.5) or math_max(1, Size.item.height_default * 0.5)
    if current_anchor_y then
        if math_abs(candidate_sy - current_anchor_y) <= line_tol then
            logger.dbg("ReaderKeySelection: Quick move rejected - did not clear current line.")
            return nil
        end
        if dy < 0 and candidate_sy >= current_anchor_y - line_tol then return nil end
        if dy > 0 and candidate_sy <= current_anchor_y + line_tol then return nil end
    end

    logger.dbg("ReaderKeySelection: Quick vertical jump success to:", candidate.word)
    return candidate
end

function ReaderKeySelection:_getAdjacentWordRolling(word, direction, lock_line_center_y, lock_line_tolerance)
    if not word or not word.pos0 then return nil end
    local is_forward_physical = (not self.mirroredUI and direction > 0) or (self.mirroredUI and direction < 0)
    if self.invert_ui_layout then
        is_forward_physical = not is_forward_physical
        direction = -direction
    end
    -- If we're on one half of a split word, the next 'line' is just the other half.
    if self:_isSplitHyphenatedWord(word) then
        if is_forward_physical and word.is_split_fragment == "head" then
            logger.dbg("ReaderKeySelection: Internal jump Forward -> Tail")
            word.is_split_fragment = "tail"
            return word
        elseif not is_forward_physical and word.is_split_fragment == "tail" then
            logger.dbg("ReaderKeySelection: Internal jump Backward -> Head")
            word.is_split_fragment = "head"
            return word
        end
    end
    local doc = self.ui.document
    if not doc then return nil end -- document was closed out from under a queued key event
    -- Map physical direction to logical XPointer direction
    local logical_dir = self.mirroredUI and -direction or direction

    -- Advance strictly via logical XPointer to perfectly step over BiDi traps
    local next_xp = logical_dir > 0 and doc:getNextVisibleWordStart(word.pos0) or doc:getPrevVisibleWordStart(word.pos0)
    if not next_xp or next_xp == word.pos0 then
        logger.dbg("ReaderKeySelection: Reached logical end of stream.")
        return nil
    end
    -- For hyphenated words straddled across different pages, tails are not detected so we need to physically
    -- probe for them, otherwise indicator will hit a boundary before the fragment.
    if not doc:isXPointerInCurrentPage(next_xp) then
        logger.dbg("ReaderKeySelection: Logical boundary hit. Attempting physical horizontal probe.")
        local head_is_left = self.mirroredUI
        if self.invert_ui_layout then
            head_is_left = not head_is_left
        end
        local probe = {}
        if head_is_left then
            probe.x = is_forward_physical and (word.sbox.x - 10) or (word.sbox.x + word.sbox.w + 10)
        else
            probe.x = is_forward_physical and (word.sbox.x + word.sbox.w + 10) or (word.sbox.x - 10)
        end
        probe.y = lock_line_center_y or (word.sbox.y + word.sbox.h * 0.5)
        local probe_word = self:_getWordFromScreenPoint(probe.x, probe.y, direction, 0)

        if probe_word and probe_word.sbox and probe_word.pos0 ~= word.pos0 then
            -- Directional Entry state stamping
            if not probe_word.is_split_fragment and self:_isSplitHyphenatedWord(probe_word) then
                probe_word.is_split_fragment = is_forward_physical and "head" or "tail"
            end
            logger.dbg("ReaderKeySelection: Physical probe rescued word:", probe_word.word)
            return probe_word
        end
        return nil
    end

    -- Recover the word's end pointer logically
    local end_xp = doc:getNextVisibleWordEnd(next_xp)
    if not end_xp then return nil end
    -- Reconstruct the full word indicator object natively
    local word_boxes = doc:getScreenBoxesFromPositions(next_xp, end_xp, true)
    if not word_boxes or #word_boxes == 0 then return nil end
    local candidate = {
        word = doc:getTextFromXPointers(next_xp, end_xp),
        pos0 = next_xp,
        pos1 = end_xp,
        sbox = Geom.boundingBox(word_boxes),
        segments = word_boxes,
    }
    -- Directional Entry: Stamp the initial state on newly discovered split words
    if not candidate.is_split_fragment and self:_isSplitHyphenatedWord(candidate) then
        if is_forward_physical then
            logger.dbg("ReaderKeySelection: External entry Forward -> Head")
            candidate.is_split_fragment = "head"
        else
            logger.dbg("ReaderKeySelection: External entry Backward -> Tail")
            candidate.is_split_fragment = "tail"
        end
    end
    -- Enforce the physical bounds logic for rolling within a locked line if provided
    if lock_line_center_y and lock_line_tolerance then
        local candidate_center_y = candidate.sbox.y + candidate.sbox.h * 0.5
        if math_abs(candidate_center_y - lock_line_center_y) > lock_line_tolerance then
            return nil
        end
    end

    return candidate
end

function ReaderKeySelection:_getAdjacentLineWordRolling(word, direction, preferred_center_x)
    if not (word and word.pos0 and word.sbox) then return end

    local doc = self.ui.document
    if not doc then return nil end -- document was closed out from under a queued key event
    local target_x = preferred_center_x or (word.sbox.x + word.sbox.w * 0.5)

    -- Align to the physical top of the line to prevent offset drift
    local start_sy
    if word.is_split_fragment == "head" and word.segments then
        start_sy = word.segments[1].y
    elseif word.is_split_fragment == "tail" and word.segments then
        start_sy = word.segments[#word.segments].y
    else
        -- Page Boundary Fallback
        local valid_xp = doc:isXPointerInCurrentPage(word.pos0) and word.pos0 or word.pos1
        start_sy = doc:getScreenPositionFromXPointer(valid_xp) or word.sbox.y
    end

    local logical_h = Size.item.height_default
    local line_tol = logical_h * 0.3

    logger.dbg("ReaderKeySelection: Start ultra-lean search. AnchorY:", start_sy, "| TargetX:", target_x, "| Dir:", direction)

    local current_xp = word.pos0
    local target_line_y, fallback_sx, fallback_sy = nil, nil, nil

    -- Phase 1: Fast logical skip (Burn through the current line and break immediately)
    for _ = 1, 80 do
        local next_xp = direction > 0 and doc:getNextVisibleWordStart(current_xp) or doc:getPrevVisibleWordStart(current_xp)
        if not next_xp or next_xp == current_xp then
            logger.dbg("ReaderKeySelection: Break - end of stream.")
            break
        end
        current_xp = next_xp

        if not doc:isXPointerInCurrentPage(next_xp) then
            logger.dbg("ReaderKeySelection: Break - hit page boundary.")
            break
        end

        local sy, sx = doc:getScreenPositionFromXPointer(next_xp)
        if not sy or not sx then break end

        local is_new_line = (direction > 0 and sy > start_sy + line_tol) or (direction < 0 and sy < start_sy - line_tol)
        if is_new_line then
            target_line_y, fallback_sx, fallback_sy = sy, sx, sy
            logger.dbg("ReaderKeySelection: Target line hit at Y:", sy, "- Breaking loop.")
            break -- The magic bullet: Stop scanning. We have our Y-coordinate.
        end
    end

    -- Phase 2: Physical Probe (The single heavy lift)
    local probe = {}
    probe.x = target_x
    probe.y = target_line_y or (start_sy + (direction * logical_h))
    local probe_word = doc:getWordFromPosition(probe, true)

    local best_word = nil
    if probe_word and probe_word.sbox and probe_word.pos0 ~= word.pos0 then
        local evaluate_y
        -- Determine fragment state and adjust physical Y before clamping
        probe_word, evaluate_y = self:_resolveSplitWordFromX(probe_word, target_x)
        -- Strict Y-Clamp to prevent <br/> boxes or fuzzy search drift
        if not (evaluate_y and target_line_y and math_abs(evaluate_y - target_line_y) > line_tol) then
            best_word = probe_word
        else
            logger.dbg("ReaderKeySelection: Physical probe rejected - out of bounds:", evaluate_y)
        end
    end

    -- Phase 3: Fallback (If the line is short and the physical probe grabbed empty space)
    if not best_word and fallback_sx and fallback_sy then
        logger.dbg("ReaderKeySelection: Probe failed. Falling back to logical edge word.")
        probe.x = fallback_sx
        probe.y = fallback_sy
        best_word = doc:getWordFromPosition(probe, true)
    end

    if best_word then
        logger.dbg("ReaderKeySelection: Success. Best word:", best_word.word)
    else
        logger.dbg("ReaderKeySelection: Failed to find valid adjacent word.")
    end

    return best_word
end

-- Returns the text lines currently on screen (PDF/DjVu), in document order, each as
-- { page, line_no, rect (on screen), words = { { word_no, x0, x1, y0, y1, x, y } } (visible ones only), is_rtl }.
-- line_no and word_no are the indices in the page text boxes.
-- They are kept until the view changes or the indicator is stopped: don't modify them.
function ReaderKeySelection:_getPagingLines()
    -- An ongoing selection can't leave the page it was started on.
    local hold_pos = self._start_indicator_highlight and self.ui.highlight.hold_pos
    local pages = {}
    for _, page in ipairs(self.view:getCurrentPageList()) do
        if not hold_pos or hold_pos.page == page then
            table.insert(pages, page)
        end
    end
    local key = self:_getPagingLinesKey(pages)
    if self._paging_lines_key ~= key then
        self._paging_lines = self:_buildPagingLines(pages)
        self._paging_lines_key = key
    end
    return self._paging_lines
end

-- Identifies what the position of the lines on screen depends on.
function ReaderKeySelection:_getPagingLinesKey(pages)
    local key = { table.concat(pages, ","), self.view.page_scroll and "scroll" or "page" }
    local function addState(state, visible_area)
        for _, v in ipairs{ state.page, state.zoom, state.offset.x, state.offset.y,
                visible_area.x, visible_area.y, visible_area.w, visible_area.h } do
            table.insert(key, v)
        end
    end
    if self.view.page_scroll then
        for _, state in ipairs(self.view.page_states) do
            addState(state, state.visible_area)
        end
    else
        addState(self.view.state, self.view.visible_area)
    end
    self.ui.document.configurable:hash(key) -- reflow and OCR settings
    return table.concat(key, "|")
end

function ReaderKeySelection:_buildPagingLines(pages)
    local lines = {}
    for _, page in ipairs(pages) do
        local ok, boxes = pcall(self.ui.document.getDisplayedTextBoxes, self.ui.document, page)
        if not ok then
            logger.warn("ReaderKeySelection: failed getting text boxes:", boxes)
            boxes = nil
        end
        local area = boxes and self.view:getScreenPageArea(page)
        for line_no, line_box in ipairs(area and boxes or {}) do
            local rect = #line_box > 0 and self:_pagingBoxToScreen(page, line_box)
            if rect then
                local words = {}
                for word_no, word_box in ipairs(line_box) do
                    local r = self:_pagingBoxToScreen(page, word_box)
                    local x = r and r.x + r.w * 0.5
                    local y = r and r.y + r.h * 0.5
                    if r and x >= area.x and x < area.x + area.w and y >= area.y and y < area.y + area.h then
                        table.insert(words, {
                            word_no = word_no,
                            x0 = r.x, x1 = r.x + r.w, y0 = r.y, y1 = r.y + r.h, x = x, y = y,
                        })
                    end
                end
                if #words > 0 then
                    local first, last = line_box[1], line_box[#line_box]
                    local line_dx = (last.x0 + last.x1) - (first.x0 + first.x1)
                    local line_dy = (last.y0 + last.y1) - (first.y0 + first.y1)
                    table.insert(lines, {
                        page = page,
                        line_no = line_no,
                        rect = rect,
                        words = words,
                        is_rtl = line_dx < 0 and math_abs(line_dx) >= math_abs(line_dy),
                    })
                end
            end
        end
    end
    return lines
end

function ReaderKeySelection:_pagingBoxToScreen(page, box)
    return self.view:pageToScreenTransform(page, Geom:new{
        x = box.x0, y = box.y0, w = box.x1 - box.x0, h = box.y1 - box.y0,
    })
end

-- Returns the indices of the line and word at (or nearest to) the center of rect.
function ReaderKeySelection:_getPagingWordAtRect(lines, rect)
    local x, y = rect.x + rect.w * 0.5, rect.y + rect.h * 0.5
    local best_line, best_word, best_dist, best_center_dist
    for i, line in ipairs(lines) do
        for j, word in ipairs(line.words) do
            local center_dist = (word.x - x)^2 + (word.y - y)^2
            local inside = x >= word.x0 and x <= word.x1 and y >= word.y0 and y <= word.y1
            local dist = inside and 0 or center_dist
            -- Boxes may overlap: prefer the one we're centered on.
            if not best_dist or dist < best_dist or (dist == best_dist and center_dist < best_center_dist) then
                best_line, best_word, best_dist, best_center_dist = i, j, dist, center_dist
            end
        end
    end
    return best_line, best_word
end

-- Returns a copy of rect centered on the given word.
function ReaderKeySelection:_getPagingWordRect(lines, line_idx, word_idx, rect)
    local word = lines[line_idx].words[word_idx]
    rect = rect:copy()
    rect.x = word.x - rect.w * 0.5
    rect.y = word.y - rect.h * 0.5
    return rect
end

-- Returns the position of a word relative to the one the ongoing selection was started on:
-- negative if before, 0 if same, positive if after, nil if there is no selection or with crosshairs.
function ReaderKeySelection:_compareToSelectionStart(line, word)
    local start = self._start_indicator_highlight and self._selection_start
    if not start or start.page ~= line.page then return end
    if line.line_no ~= start.line_no then
        return line.line_no - start.line_no
    end
    return word.word_no - start.word_no
end

-- With an I-beam, a selection starts at the left side of the word it was started on (in left to right text): this
-- word is included when selecting forward, but not when selecting backward.
function ReaderKeySelection:_updateSelectionStart(lines, line, word)
    local pos = self:_compareToSelectionStart(line, word)
    if not pos or self._selection_empty then return end
    local first, before_first
    for _, l in ipairs(lines) do
        for _, w in ipairs(l.words) do
            local p = self:_compareToSelectionStart(l, w)
            if p and p < 0 then
                before_first = w
            elseif p == 0 then
                first = w
            end
        end
    end
    local from = pos < 0 and before_first or first
    if from then
        self.ui.highlight:moveSelectionStart({ x = from.x, y = from.y })
    end
end

-- Returns where to draw the I-beam: before the word, or after it if it ends the ongoing selection.
function ReaderKeySelection:_getPagingIBeamRect(line, word)
    local pos = self:_compareToSelectionStart(line, word)
    local at_end = pos ~= nil and pos >= 0 and not self._selection_empty
    return self:_getIBeamRect(word.x0, word.x1, word.y0, word.y1, at_end ~= line.is_rtl)
end

-- Returns where to draw the I-beam, on the left or right side of a box.
function ReaderKeySelection:_getIBeamRect(x0, x1, y0, y1, is_on_right)
    local rect = Geom:new{ w = IBEAM_BAR_W + 2 * IBEAM_SERIF_W, h = math.ceil(y1 - y0) }
    local bar_x -- left side of the vertical bar, just outside of the box
    if is_on_right then
        bar_x = math.ceil(x1)
    else
        bar_x = math_floor(x0) - IBEAM_BAR_W
    end
    bar_x = math_max(0, math_min(bar_x, self.screen_w - IBEAM_BAR_W))
    rect.x = bar_x - IBEAM_SERIF_W
    rect.y = math_floor(y0)
    return rect
end

local function getGap(pos, from, to)
    return math_max(from - pos, pos - to, 0)
end

local function linesOverlapHorizontally(a, b)
    return a.rect.x < b.rect.x + b.rect.w and b.rect.x < a.rect.x + a.rect.w
end

-- Returns the index of the line above (dy = -1) or below (dy = 1), at about the given distance
-- (0: the closest one), preferring lines in the same column as the current one.
function ReaderKeySelection:_getPagingAdjacentLine(lines, line_idx, dy, distance, anchor_x)
    local current = lines[line_idx]
    local function getOffset(line, from)
        return ((line.rect.y + line.rect.h * 0.5) - (from.rect.y + from.rect.h * 0.5)) * dy
    end
    local function isPast(line, from)
        return getOffset(line, from) > math_min(line.rect.h, from.rect.h) * 0.5
    end
    local function findClosest(filter)
        local best, best_score
        for i, line in ipairs(lines) do
            if isPast(line, current) and filter(line) then
                local score = math_abs(getOffset(line, current) - distance)
                if not best or score < best_score then
                    best, best_score = i, score
                end
            end
        end
        if not best then return end
        -- Among the lines on that same row, take the one nearest to where we come from.
        local row, best_gap = lines[best], nil
        for i, line in ipairs(lines) do
            if isPast(line, current) and not isPast(line, row) and not isPast(row, line) and filter(line) then
                local gap = getGap(anchor_x, line.rect.x, line.rect.x + line.rect.w)
                if not best_gap or gap < best_gap then
                    best, best_gap = i, gap
                end
            end
        end
        return best
    end

    local target = findClosest(function(line) return linesOverlapHorizontally(line, current) end)
    if not target then
        return findClosest(function() return true end)
    end
    if distance == 0 then
        -- We may have jumped over a line that is in this column, but not right below/above the
        -- current one (e.g. a centered title after the short last line of a paragraph).
        local target_line = lines[target]
        return findClosest(function(line)
            return isPast(target_line, line) and linesOverlapHorizontally(line, target_line)
        end) or target
    end
    return target
end

-- Moves the indicator to an adjacent word or line.
-- Returns whether it has moved, or nil if there is no text to move on.
function ReaderKeySelection:_moveIndicatorByWordPaging(dx, dy, quick_move)
    local lines = self:_getPagingLines()
    local line_idx, word_idx = self:_getPagingWordAtRect(lines, self._current_indicator_pos)
    if not line_idx then return end

    local new_line_idx, new_word_idx = line_idx, word_idx
    local was_empty = self._selection_empty
    if dy ~= 0 then
        if not self._last_move_was_vertical or not self._vertical_move_anchor_x then
            -- remember x coordinate, so going through a short line doesn't make us drift
            self._vertical_move_anchor_x = self._current_indicator_pos.x + self._current_indicator_pos.w * 0.5
        end
        self._last_move_was_vertical = true
        local anchor_x = self._vertical_move_anchor_x
        local distance = quick_move and self.view.visible_area.h * (1/5) or 0
        new_line_idx = self:_getPagingAdjacentLine(lines, line_idx, dy, distance, anchor_x)
        if not new_line_idx then return false end
        self._selection_empty = false
        local best_gap
        for i, word in ipairs(lines[new_line_idx].words) do
            local gap = getGap(anchor_x, word.x0, word.x1)
            if not best_gap or gap < best_gap then
                new_word_idx, best_gap = i, gap
            end
        end
    else
        self._last_move_was_vertical = false
        self._vertical_move_anchor_x = nil
        local step = lines[line_idx].is_rtl and -dx or dx
        for _ = 1, quick_move and 4 or 1 do
            local line = lines[new_line_idx]
            local on_start = self:_compareToSelectionStart(line, line.words[new_word_idx]) == 0
            if on_start and self._selection_empty and step > 0 then
                self._selection_empty = false -- select the first word
            elseif on_start and not self._selection_empty and step < 0 then
                self._selection_empty = true -- unselect it
            else
                if line.words[new_word_idx + step] then
                    new_word_idx = new_word_idx + step
                elseif not quick_move and lines[new_line_idx + step] then
                    -- wrap to the next/previous line
                    new_line_idx = new_line_idx + step
                    new_word_idx = step > 0 and 1 or #lines[new_line_idx].words
                else
                    break
                end
                line = lines[new_line_idx]
                -- Coming back from before the first word: we're at its start.
                self._selection_empty = step > 0
                    and self:_compareToSelectionStart(line, line.words[new_word_idx]) == 0
            end
        end
    end
    if new_line_idx == line_idx and new_word_idx == word_idx and self._selection_empty == was_empty then
        return false
    end
    local new_line = lines[new_line_idx]
    self:_updateSelectionStart(lines, new_line, new_line.words[new_word_idx])
    self:_setIndicatorRect(
        self:_getPagingWordRect(lines, new_line_idx, new_word_idx, self._current_indicator_pos),
        self:_getPagingIBeamRect(new_line, new_line.words[new_word_idx])
    )
    return true
end

function ReaderKeySelection:_moveIndicatorFreeFormPaging(dx, dy, quick_move)
    local quick_move_distance_dx = self.view.visible_area.w * (1/5) -- quick move distance: fifth of visible_area
    local quick_move_distance_dy = self.view.visible_area.h * (1/5)
    -- single move distance, user adjustable, default value (4) capable to move on word with small font size and narrow line height
    local move_distance = Size.item.height_default / (G_reader_settings:readSetting("highlight_non_touch_factor") or 4)
    local rect = self._current_indicator_pos:copy()
    if quick_move then
        rect.x = rect.x + quick_move_distance_dx * dx
        rect.y = rect.y + quick_move_distance_dy * dy
    else
        local now = time:now()
        if dx == self._last_indicator_move_args.dx and dy == self._last_indicator_move_args.dy then
            local diff = now - self._last_indicator_move_args.time
            -- if user presses same arrow key within 1 second (default, user adjustable), speed up
            -- double press: 4 single move distances, usually move to next word or line
            -- triple press: 16 single distances, usually skip several words or lines
            -- quadruple press: 64 single distances, almost move to screen edge
            if G_reader_settings:nilOrTrue("highlight_non_touch_spedup") then
                -- user selects whether to use 'constant' or [this] 'sped up' rate (speed-up on by default)
                local t_inter = G_reader_settings:readSetting("highlight_non_touch_interval") or 1
                if diff < time.s( t_inter ) then
                    move_distance = self._last_indicator_move_args.distance * 4
                end
            end
        end
        rect.x = rect.x + move_distance * dx
        rect.y = rect.y + move_distance * dy
        self._last_indicator_move_args.distance = move_distance
        self._last_indicator_move_args.dx = dx
        self._last_indicator_move_args.dy = dy
        self._last_indicator_move_args.time = now
    end
    if rect.x < 0 then
        rect.x = 0
    end
    if rect.x + rect.w > self.view.visible_area.w then
        rect.x = self.view.visible_area.w - rect.w
    end
    if rect.y < 0 then
        rect.y = 0
    end
    if rect.y + rect.h > self.view.visible_area.h then
        rect.y = self.view.visible_area.h - rect.h
    end
    local moved = rect.x ~= self._current_indicator_pos.x or rect.y ~= self._current_indicator_pos.y
    self:_setIndicatorRect(rect)
    return moved
end

function ReaderKeySelection:_createHighlightGesture(gesture)
    local point = self._current_indicator_pos:copy()
    point.x = point.x + point.w * 0.5
    point.y = point.y + point.h * 0.5
    point.w = 0
    point.h = 0
    return {
        ges = gesture,
        pos = point,
        time = time.realtime(),
        from_keyselection = true,
    }
end

return ReaderKeySelection
