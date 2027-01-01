local BD = require("ui/bidi")
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local bit = require("bit")
local logger = require("logger")
local util = require("util")
local Screen = Device.screen
--[[
Wrapper Widget that manages focus for a whole dialog

supports a 2D model of active elements

e.g.:
    layout = {
        { textinput, textinput,    item },
        { okbutton,  cancelbutton, item },
        { nil,       item,         nil  },
        { nil,       item,         nil  },
        { nil,       item,         nil  },
    }
Navigate the layout by trying to avoid not set or nil value.
Provide a simple wrap around in the vertical direction.
The first element of the first table must be valid to ensure
to not get stuck in an invalid position.

but notice that this does _not_ do the layout for you,
it rather defines an abstract layout.
]]
local FocusManager = InputContainer:extend{
    selected = nil, -- defaults to x=1, y=1
    layout = nil, -- mandatory
    movement_allowed = { x = true, y = true },
    key_events_enabled = true,
    -- Widgets that bind keys the focus manager also uses set this; see releaseFocusKeys.
    focus_keys_callback = nil,
    released_focus_keys = nil,
}

-- Only build the default mappings once on initialization, or when an external keyboard is (dis-)/connected.
-- We'll make copies during instantiation.
local KEY_EVENTS
local BUILTIN_KEY_EVENTS
local EXTRA_KEY_EVENTS
-- The device caps the mappings above were built from.
local mappings_has_dpad

local function populateEventMappings()
    KEY_EVENTS = {}
    BUILTIN_KEY_EVENTS = {}
    EXTRA_KEY_EVENTS = {}
    mappings_has_dpad = Device:hasDPad()

    if Device:hasDPad() then
        local event_keys = {}
        -- these will all generate the same event, just with different arguments
        table.insert(event_keys, { "FocusUp",    { { "Up" },    event = "FocusMove", args = {0, -1} } })
        table.insert(event_keys, { "FocusRight", { { "Right" }, event = "FocusMove", args = {1,  0} } })
        table.insert(event_keys, { "FocusDown",  { { "Down" },  event = "FocusMove", args = {0,  1} } })
        table.insert(event_keys, { "Press",      { { "Press" }, event = "Press" } })
        local FEW_KEYS_END_INDEX = #event_keys -- Few keys device: only setup up, down, right and press

        table.insert(event_keys, { "FocusLeft",  { { "Left" },  event = "FocusMove", args = {-1, 0} } })

        table.insert(event_keys, { "Home",           { { "Home" },         event = "Home" } })
        -- Advanced features: more event handlers can be enabled via settings.reader.lua in a similar manner
        table.insert(event_keys, { "HoldContext",    { { "ContextMenu" },  event = "Hold" } })
        table.insert(event_keys, { "HoldShift",      { { "Shift", "Press" }, event = "Hold" } })
        table.insert(event_keys, { "HoldScreenKB",   { { "ScreenKB", "Press" }, event = "Hold" } })
        table.insert(event_keys, { "HoldSymAA",      { { "Sym", "AA" },    event = "Hold" } })
        -- half rows/columns move, it is helpful for slow device like Kindle DX to move quickly
        table.insert(event_keys, { "HalfFocusUp",    { { "Alt", "Up" },    event = "FocusHalfMove", args = {"up"} } })
        table.insert(event_keys, { "HalfFocusRight", { { "Alt", "Right" }, event = "FocusHalfMove", args = {"right"} } })
        table.insert(event_keys, { "HalfFocusDown",  { { "Alt", "Down" },  event = "FocusHalfMove", args = {"down"} } })
        table.insert(event_keys, { "HalfFocusLeft",  { { "Alt", "Left" },  event = "FocusHalfMove", args = {"left"} } })
        -- for PC navigation behavior support
        table.insert(event_keys, { "FocusNext",      { { "Tab" },          event = "FocusNext" } })
        table.insert(event_keys, { "FocusPrevious",  { { "Shift", "Tab" }, event = "FocusPrevious" } })
        local NORMAL_KEYS_END_INDEX = #event_keys

        for i = 1, FEW_KEYS_END_INDEX do
            local key_name = event_keys[i][1]
            KEY_EVENTS[key_name] = event_keys[i][2]
            BUILTIN_KEY_EVENTS[key_name] = event_keys[i][2]
        end
        if not Device:hasFewKeys() then
            for i = FEW_KEYS_END_INDEX+1, NORMAL_KEYS_END_INDEX do
                local key_name = event_keys[i][1]
                KEY_EVENTS[key_name] = event_keys[i][2]
                BUILTIN_KEY_EVENTS[key_name] = event_keys[i][2]
            end
            local focus_manager_setting = G_reader_settings:child("focus_manager")
            -- Enable advanced feature, like Hold, FocusNext, FocusPrevious
            -- Can also add extra arrow keys like using A, W, D, S for Left, Up, Right, Down
            local alternative_keymaps = focus_manager_setting:readSetting("alternative_keymaps")
            if type(alternative_keymaps) == "table" then
                for i = 1, #event_keys do
                    local key_name = event_keys[i][1]
                    local alternative_keymap = alternative_keymaps[key_name]
                    if alternative_keymap then
                        local handler_defition = util.tableDeepCopy(event_keys[i][2])
                        handler_defition[1] = alternative_keymap -- replace sample key combinations
                        local new_event_key = "Alternative" .. key_name
                        KEY_EVENTS[new_event_key] = handler_defition
                        EXTRA_KEY_EVENTS[new_event_key] = handler_defition
                    end
                end
            end
        end
    end
end

populateEventMappings()

function FocusManager:_init()
    InputContainer._init(self)

    -- The mappings are only refreshed by the hot-plug handlers below, which only
    -- run if a FocusManager is in the window stack when the event is broadcast.
    -- If the D-pad cap changed while none was, they're stale.
    if mappings_has_dpad ~= Device:hasDPad() then
        populateEventMappings()
    end

    -- These *need* to be instance-specific, hence the copy
    if not self.selected then
        self.selected = { x = 1, y = 1 }
    else
        self.selected = {x = self.selected.x, y = self.selected.y }
    end

    -- Ditto, as each widget may choose their own custom key bindings
    if next(KEY_EVENTS) then
        self.key_events = util.tableDeepCopy(KEY_EVENTS)
    end
    -- We should be fine with a simple ref for those, though
    self.builtin_key_events = BUILTIN_KEY_EVENTS
    self.extra_key_events = EXTRA_KEY_EVENTS
end

--- Releases focus keys a widget wants for itself, e.g. the horizontal moves in a
--- single-column menu. They stay released when a keyboard hot-plug re-merges the
--- default mappings.
--- SCOPE: this only guarantees FocusManager's own base key_events (built by
--- populateEventMappings, e.g., FocusLeft/FocusRight/FocusHalfMove/...) stay
--- released. It does NOT protect keys a subclass adds itself (e.g., Menu's
--- ShowGotoDialog/FirstPage/LastPage): if that subclass's own key-rebuilding
--- method (e.g. Menu:registerKeyEvents) reassigns such a key unconditionally on
--- external-keyboard connect/disconnect, the release will silently be undone.
--- A subclass that needs to release one of its own keys is responsible for
--- checking self.released_focus_keys itself before rebinding it.
function FocusManager:releaseFocusKeys(...)
    if not self.released_focus_keys then
        self.released_focus_keys = {}
    end
    for _, name in ipairs({...}) do
        self.released_focus_keys[name] = true
        self.key_events[name] = nil
    end
end

-- Re-drop the released keys after the defaults came back, and let the widget
-- rebind its own keys: a hot-plug may just have brought a D-Pad along.
-- The widget makes the first call itself, once it is fully built; we're not
-- calling this from _init, where its own bindings aren't in place yet.
function FocusManager:_refreshFocusKeys()
    for name in pairs(self.released_focus_keys or {}) do
        self.key_events[name] = nil
    end
    if self.focus_keys_callback then
        self:focus_keys_callback()
    end
end

function FocusManager:isAlternativeKey(key)
    for _, seq in pairs(self.extra_key_events) do
        for _, oneseq in ipairs(seq) do
            if key:match(oneseq) then
                return true
            end
        end
    end
    return false
end

function FocusManager:onFocusHalfMove(args)
    if not self.layout then
        return false
    end
    local direction = unpack(args)
    local x, y = self.selected.x, self.selected.y
    local row = self.layout[self.selected.y]
    local dx, dy = 0, 0
    if direction == "up" then
        dy = - math.floor(#self.layout / 2)
        if dy == 0 then
            dy = -1
        elseif dy + y <= 0 then
            dy = -y + 1 -- first row
        end
    elseif direction == "down" then
        dy = math.floor(#self.layout / 2)
        if dy == 0 then
            dy = 1
        elseif dy + y > #self.layout then
            dy = #self.layout - y -- last row
        end
    elseif direction == "left" then
        dx = - math.floor(#row / 2)
        if BD.mirroredUILayout() then dx = -dx end
        if dx == 0 then
            dx = -1
        elseif dx + x <= 0 then
            dx = -x + 1 -- first column
        end
    elseif direction == "right" then
        dx = math.floor(#row / 2)
        if BD.mirroredUILayout() then dx = -dx end
        if dx == 0 then
            dx = 1
        elseif dx + x > #row then
            dx = #row - x -- last column
        end
    end
    if dx ~= 0 and BD.mirroredUILayout() then
        -- When in RTL we mirror horizontally the elements/buttons on the screen, however we don't mirror self.layout
        -- therefore we must account for this when moving the focus. Since we're already inverting dx in the FocusMove
        -- method, we need to "unfix" our value here, before calling onFocusMove, where it will be flipped again.
        dx = -dx
    end
    return self:onFocusMove({dx, dy})
end

function FocusManager:onPress()
    return self:sendTapEventToFocusedWidget()
end

function FocusManager:onHold()
    return self:sendHoldEventToFocusedWidget()
end

-- for tab key
function FocusManager:onFocusNext()
    if not self.layout then
        return false
    end
    local x, y = self.selected.x, self.selected.y
    local row = self.layout[y]
    local dx, dy = 1, 0
    if not row[x + dx] then -- beyond end of column, go to next row
        dx, dy = 0, 1
    end
    return self:onFocusMove({dx, dy})
end

-- for backtab key
function FocusManager:onFocusPrevious()
    if not self.layout then
        return false
    end
    local x, y = self.selected.x, self.selected.y
    local row = self.layout[y]
    local dx, dy = -1, 0
    if not row[x + dx] then -- beyond start of column, go to previous row
        dx, dy = 0, -1
    end
    return self:onFocusMove({dx, dy})
end

function FocusManager:onFocusMove(args)
    if not self.layout then -- allow parent focus manager to handle the event
        return false
    end
    local dx, dy = unpack(args)

    -- Flip horizontal direction in RTL mode
    if dx ~= 0 and BD.mirroredUILayout() then
        -- When in RTL we mirror horizontally the elements/buttons on the screen, however we don't mirror self.layout
        -- therefore we must account for this when moving the focus.
        dx = -dx
    end

    if (dx ~= 0 and not self.movement_allowed.x)
        or (dy ~= 0 and not self.movement_allowed.y) then
        return true
    end

    if not self.layout[self.selected.y] or not self.layout[self.selected.y][self.selected.x] then
        logger.dbg("FocusManager: no currently selected widget found")
        return true
    end
    local current_item = self.layout[self.selected.y][self.selected.x]
    while true do
        if not self.layout[self.selected.y + dy] then
            --horizontal border, try to wraparound
            if not self:_wrapAroundY(dy) then
                break
            end
        elseif not self.layout[self.selected.y + dy][self.selected.x] then
            --inner horizontal border, trying to be clever and step down
            if not self:_verticalStep(dy) then
                break
            end
        elseif not self.layout[self.selected.y + dy][self.selected.x + dx] then
            --vertical border, try to wraparound
            if not self:_wrapAroundX(dx) then
                break
            end
        else
            self.selected.y = self.selected.y + dy
            self.selected.x = self.selected.x + dx
        end
        logger.dbg("FocusManager cursor position is:", self.selected.x, ",", self.selected.y)

        if self.layout[self.selected.y][self.selected.x] ~= current_item
        or not self.layout[self.selected.y][self.selected.x].is_inactive then
            -- we found a different object to focus
            local next_item = self.layout[self.selected.y][self.selected.x]
            current_item:handleEvent(Event:new("Unfocus"))
            next_item:handleEvent(Event:new("Focus"))
            self:_repaintFocusChange(current_item, next_item)
            break
        end
    end
    return true
end

-- An item that knows where its focus indicator is, and can paint it on its own.
local function canFastRepaint(item)
    return item.getFocusIndicatorRegion and item.repaintFocusIndicator
end

-- How far a focus border can grow outside an item's dimen: FrameContainer's default focus border
-- makes its frame grow by up to twice its size, towards the right and bottom.
local FOCUS_BORDER_MARGIN = Size.border.window * 4

-- The region covering both items, with room for focus borders spilling out of their dimen.
-- Returns nil if we can't tell where the items are.
local function getFocusChangeRegion(prev_item, next_item)
    local prev_dimen = prev_item.dimen
    local next_dimen = next_item.dimen
    if not (prev_dimen and next_dimen)
            or prev_dimen.w <= 0 or prev_dimen.h <= 0
            or next_dimen.w <= 0 or next_dimen.h <= 0 then
        return nil
    end
    local x1 = math.max(math.min(prev_dimen.x, next_dimen.x) - FOCUS_BORDER_MARGIN, 0)
    local y1 = math.max(math.min(prev_dimen.y, next_dimen.y) - FOCUS_BORDER_MARGIN, 0)
    local x2 = math.min(math.max(prev_dimen.x + prev_dimen.w, next_dimen.x + next_dimen.w) + FOCUS_BORDER_MARGIN,
                        Screen:getWidth())
    local y2 = math.min(math.max(prev_dimen.y + prev_dimen.h, next_dimen.y + next_dimen.h) + FOCUS_BORDER_MARGIN,
                        Screen:getHeight())
    if x2 <= x1 or y2 <= y1 then
        return nil
    end
    return Geom:new{ x = x1, y = y1, w = x2 - x1, h = y2 - y1 }
end

--- Repaint after focus moved from one item to another.
--- When both items can paint their focus indicator on their own, we paint and refresh
--- only those two indicators; otherwise we let the parent repaint it all.
--- Neither a fast nor a ui refresh counts toward a flashing eink refresh.
function FocusManager:_repaintFocusChange(prev_item, next_item)
    local parent = self.show_parent or self
    -- Painting outside UIManager's paint-pass skips Screen:beforePaint(), which is
    -- where forced HW rotation gets asserted; leave those screens the stock path.
    if not Screen.forced_rotation
            and canFastRepaint(prev_item) and canFastRepaint(next_item)
            and UIManager:getTopmostVisibleWidget() == parent then
        local prev_region = prev_item:getFocusIndicatorRegion()
        local next_region = next_item:getFocusIndicatorRegion()
        if prev_region and next_region
                and prev_item:repaintFocusIndicator(Screen.bb)
                and next_item:repaintFocusIndicator(Screen.bb) then
            -- Refresh each one on its own, so nothing between the two items is touched.
            UIManager:setDirty(nil, "fast", prev_region)
            UIManager:setDirty(nil, "fast", next_region)
            return
        end
    end
    -- We have to repaint the widget whole, unless we can exclusively refresh the area around the two items.
    -- That refresh is "ui" rather than "fast": "fast" is lossy (i.e., any-shade -> B&W), which on some devices
    -- (e.g., Kindle PW5) quantises every grey in the region (e.g., disabled text, separators or underlines).
    -- The region is padded, because a focus border may grow outside the item's dimen (FrameContainer widens
    -- its own on focus). If we can't tell where the items are, the region is nil and parent is refreshed whole.
    UIManager:setDirty(parent, "ui", getFocusChangeRegion(prev_item, next_item))
end

function FocusManager:onPhysicalKeyboardConnected()
    -- Re-initialize with new keys info.
    populateEventMappings()
    -- We can't just call FocusManager._init because it will *reset* the mappings, losing our widget-specific ones (if any),
    -- and it'll call InputContainer._init, which *also* resets the touch zones.
    -- Instead, we'll just do a merge ourselves.
    util.tableMerge(self.key_events, KEY_EVENTS)
    -- populateEventMappings replaces these, so, update our refs
    self.builtin_key_events = BUILTIN_KEY_EVENTS
    self.extra_key_events = EXTRA_KEY_EVENTS
    if self.registerKeyEvents then
        self:registerKeyEvents()
    end
    -- Last, so the widget's callback sees the new refs too.
    self:_refreshFocusKeys()
end

function FocusManager:onPhysicalKeyboardDisconnected()
    InputContainer.onPhysicalKeyboardDisconnected(self)
    if Device:hasKeys() then
        self:_refreshFocusKeys()
    end
    -- Without a DPad, nothing can drive the focus anymore: don't leave a stale highlight behind.
    if not Device:hasDPad() then
        self:unfocusAll()
    end
end

-- called during InputContainer:onPhysicalKeyboardDisconnected
function FocusManager:_refreshDefaultKeyEvents(wiped)
    local prev_key_events = KEY_EVENTS
    populateEventMappings()
    self.builtin_key_events = BUILTIN_KEY_EVENTS
    self.extra_key_events = EXTRA_KEY_EVENTS
    if not Device:hasKeys() then
        -- The base class already emptied key_events.
        return
    end
    if not wiped then
        -- Nothing was cleared, so drop what disappeared from KEY_EVENTS ourselves.
        for k in pairs(prev_key_events) do
            if not KEY_EVENTS[k] then
                self.key_events[k] = nil
            end
        end
    end
    util.tableMerge(self.key_events, KEY_EVENTS)
end

-- constant, used to reset focus widget after layout recreation
-- do not send an Unfocus event
FocusManager.NOT_UNFOCUS = 1
-- do not send a Focus event
FocusManager.NOT_FOCUS = 2
-- In some cases, we may only want to send Focus events on non-Touch devices
FocusManager.FOCUS_ONLY_ON_NT = (Device:hasDPad() and not Device:isTouchDevice()) and 0 or FocusManager.NOT_FOCUS
-- And in some cases, we may want to send both events *regardless* of heuristics or device caps
FocusManager.FORCED_FOCUS = 4

--- Move focus to specified widget
function FocusManager:moveFocusTo(x, y, focus_flags)
    focus_flags = focus_flags or 0
    if not self.layout then
        return false
    end
    local current_item = nil
    if self.layout[self.selected.y] then
        current_item = self.layout[self.selected.y][self.selected.x]
    end
    local target_item = nil
    if self.layout[y] then
        target_item = self.layout[y][x]
    end
    -- The item we sent Unfocus to, when we could pin it down to a single one.
    local unfocused_item
    if target_item then
        logger.dbg("FocusManager: Move focus position to:", x, ",", y)
        self.selected.x = x
        self.selected.y = y
        -- widget create new layout on update, previous may be removed from new layout.
        if bit.band(focus_flags, FocusManager.FORCED_FOCUS) == FocusManager.FORCED_FOCUS or Device:hasDPad() then
            -- If FORCED_FOCUS was requested, we want *all* the events: mask out both NOT_ bits
            if bit.band(focus_flags, FocusManager.FORCED_FOCUS) == FocusManager.FORCED_FOCUS then
                focus_flags = bit.band(focus_flags, bit.bnot(bit.bor(FocusManager.NOT_UNFOCUS, FocusManager.NOT_FOCUS)))
            end
            if bit.band(focus_flags, FocusManager.NOT_UNFOCUS) ~= FocusManager.NOT_UNFOCUS then
                -- NOTE: We can't necessarily guarantee the integrity of self.layout,
                --       as some callers *will* mangle it and call us expecting to fix things ;).
                --       Since we do not want to leave *multiple* items (visually) focused,
                --       we potentially need to be a bit heavy-handed ;).
                if current_item and current_item ~= target_item then
                    -- This is the absolute best-case scenario, when self.layout's integrity is sound
                    current_item:handleEvent(Event:new("Unfocus"))
                    unfocused_item = current_item
                else
                    -- Couldn't find the current item, or it matches the target_item: blast the whole widget container,
                    -- just in case we still have a different, older widget visually focused.
                    -- Can easily happen if caller calls refocusWidget *after* having manually mangled self.layout.
                    self:handleEvent(Event:new("Unfocus"))
                end
            end
            if bit.band(focus_flags, FocusManager.NOT_FOCUS) ~= FocusManager.NOT_FOCUS then
                target_item:handleEvent(Event:new("Focus"))
                if unfocused_item then
                    self:_repaintFocusChange(unfocused_item, target_item)
                else
                    -- We did not unfocus a single item, so there is nothing to narrow to.
                    UIManager:setDirty(self.show_parent or self, "ui") -- "ui", same reason as _repaintFocusChange.
                end
            end
        end
        return true
    end
    return false
end

--- Take the visual focus away from every item of the layout (except `keep`, if given), and
-- repaint. Unlike moveFocusTo, this doesn't trust self.selected (a relayout may have left
-- it pointing at the wrong item), and it sends the event to each item on its own.
function FocusManager:unfocusAll(keep)
    if not self.layout then return end
    for _, row in ipairs(self.layout) do
        -- pairs() rather than ipairs() so a sparse row isn't cut short at its first hole,
        -- but rows may carry non-widget metadata under non-integer keys
        -- (e.g., BookMapRow's focused_widget_idx), so only look at integer keys.
        for k, item in pairs(row) do
            if type(k) == "number" and item ~= keep then
                item:handleEvent(Event:new("Unfocus"))
            end
        end
    end
    -- A focus border may grow outside its item's dimen, so refresh the whole widget, but no
    -- more than that. (Copy, as some widgets, e.g. TouchMenu, mutate their dimen in place.)
    local parent = self.show_parent or self
    local dimen = self.dimen
    local region = dimen and dimen.w > 0 and dimen.h > 0 and dimen:copy() or nil
    -- "ui" rather than "fast", for the same reason as in _repaintFocusChange.
    UIManager:setDirty(parent, "ui", region)
end

--- Go to the last valid item directly left or right of the current item.
-- @return false if none could be found
function FocusManager:_wrapAroundX(dx)
    local x = self.selected.x
    while self.layout[self.selected.y][x - dx] do
        x = x - dx
    end
    if x ~= self.selected.x then
        self.selected.x = x
        if not self.layout[self.selected.y][self.selected.x] then
            --call verticalStep on the current line to perform the search
            return self:_verticalStep(0)
        end
        return true
    else
        return false
    end
end

--- Go to the last valid item directly above or below the current item.
-- @return false if none could be found
function FocusManager:_wrapAroundY(dy)
    local y = self.selected.y
    while self.layout[y - dy] do
        y = y - dy
    end
    if y ~= self.selected.y then
        self.selected.y = y
        if not self.layout[self.selected.y][self.selected.x] then
            --call verticalStep on the current line to perform the search
            return self:_verticalStep(0)
        end
        return true
    else
        return false
    end
end

function FocusManager:_verticalStep(dy)
    local x = self.selected.x
    if type(self.layout[self.selected.y + dy]) ~= "table" or next(self.layout[self.selected.y + dy]) == nil then
        logger.err("[FocusManager] : Malformed layout")
        return false
    end
    --looking for the item on the line below, the closest on the left side
    while not self.layout[self.selected.y + dy][x] do
        x = x - 1
        if x == 0 then
            --if he is not on the left, must be on the right
            x = self.selected.x
            while not self.layout[self.selected.y + dy][x] do
                x = x + 1
            end
        end
    end
    self.selected.x = x
    self.selected.y = self.selected.y + dy
    return true
end

function FocusManager:getFocusItem()
    if not self.layout then
        return nil
    end
    if self.layout[self.selected.y] then
        return self.layout[self.selected.y][self.selected.x]
    end
    return nil
end

function FocusManager:_sendGestureEventToFocusedWidget(gesture)
    local focused_widget = self:getFocusItem()
    if focused_widget then
        -- center of widget position
        local point = focused_widget.dimen:copy()
        point.x = point.x + point.w / 2
        point.y = point.y + point.h / 2
        point.w = 0
        point.h = 0
        logger.dbg("FocusManager: Send", gesture, "to", point.x , ",", point.y)
        UIManager:sendEvent(Event:new("Gesture", {
            ges = gesture,
            pos = point,
            -- Lets this event through InputContainer:_onGestureFiltered when touch input is disabled
            from_focus_navigation = true,
        }))
        return true
    end
    return false
end

function FocusManager:sendTapEventToFocusedWidget()
    return self:_sendGestureEventToFocusedWidget("tap")
end

function FocusManager:sendHoldEventToFocusedWidget()
    return self:_sendGestureEventToFocusedWidget("hold")
end

function FocusManager:mergeLayoutInVertical(child, pos)
    if not child.layout then
        return
    end
    if not pos then
        pos = #self.layout + 1 -- end of row
    end
    for _, row in ipairs(child.layout) do
        table.insert(self.layout, pos, row)
        pos = pos + 1
    end
    child:disableFocusManagement(self)
end

function FocusManager:mergeLayoutInHorizontal(child)
    if not child.layout then
        return
    end
    for i, row in ipairs(child.layout) do
        local prow = self.layout[i]
        if not prow then
            prow = {}
            self.layout[i] = prow
        end
        for _, widget in ipairs(row) do
            table.insert(prow, widget)
        end
    end
    child:disableFocusManagement(self)
end

function FocusManager:disableFocusManagement(parent)
    self._parent = parent
    -- unfocus current widget in current child container
    -- parent container will call refocusWidget to focus another one
    local row = self.layout[self.selected.y]
    if row and row[self.selected.x] then
        row[self.selected.x]:handleEvent(Event:new("Unfocus"))
    end
    self.layout = nil -- turn off focus feature
end

-- constant for refocusWidget method to ease code reading
FocusManager.RENDER_NOW = false
FocusManager.RENDER_IN_NEXT_TICK = true

--- Container calls this method to re-set focus widget style
--- Some container regenerate layout on update and lose focus style
function FocusManager:refocusWidget(nextTick, focus_flags)
    -- On touch devices, we do *not* want to show visual focus changes generated programmatically,
    -- we only want to see them for actual user input events (#12361).
    if not focus_flags then
        focus_flags = FocusManager.FOCUS_ONLY_ON_NT
    end

    if not self._parent then
        if not nextTick then
            self:moveFocusTo(self.selected.x, self.selected.y, focus_flags)
        else
            -- sometimes refocusWidget called in widget's action callback
            -- widget may force repaint after callback, like Button with vsync = true
            -- then focus style will be lost, set focus style to next tick to make sure focus style painted
            UIManager:nextTick(function()
                self:moveFocusTo(self.selected.x, self.selected.y, focus_flags)
            end)
        end
    else
        self._parent:refocusWidget(nextTick, focus_flags)
        self._parent = nil
    end
end

function FocusManager:onKeyPress(key)
    -- Add check for key_events_enabled
    if not self.key_events_enabled then
        return false
    end
    return InputContainer.onKeyPress(self, key)
end
FocusManager.onKeyRepeat = FocusManager.onKeyPress

function FocusManager:getFocusableWidgetXY(widget)
    if not self.layout then
        return
    end
    for y, row in ipairs(self.layout) do
        for x, w in ipairs(row) do
            if w == widget then
                return x, y
            end
        end
    end
end

return FocusManager
