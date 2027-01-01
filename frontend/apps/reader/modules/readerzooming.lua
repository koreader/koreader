local Device = require("device")
local DocCache = require("document/doccache")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local Input = Device.input
local Screen = Device.screen
local T = require("ffi/util").template

local ReaderZooming = InputContainer:extend{
    zoom = 1.0,
    available_zoom_modes = { -- const
        "page",
        "pagewidth",
        "pageheight",
        "content",
        "contentwidth",
        "contentheight",
        "columns",
        "rows",
        "manual",
    },
    zoom_mode_label = { -- const
        page          = _("page") .. " - " .. _("full"),
        pagewidth     = _("page") .. " - " .. _("width"),
        pageheight    = _("page") .. " - " .. _("height"),
        content       = _("content") .. " - " .. _("full"),
        contentwidth  = _("content") .. " - " .. _("width"),
        contentheight = _("content") .. " - " .. _("height"),
        columns       = _("columns"),
        rows          = _("rows"),
        manual        = _("manual"),
    },
    zoom_genus_to_mode = { -- const
        [4] = "page",
        [3] = "content",
        [2] = "columns",
        [1] = "rows",
        [0] = "manual",
    },
    zoom_mode_to_genus = { -- const
        page    = 4,
        content = 3,
        columns = 2,
        rows    = 1,
        manual  = 0,
    },
    zoom_type_to_mode = { -- const
        [2] = "",
        [1] = "width",
        [0] = "height",
    },
    zoom_mode_to_type = { -- const
        [""]   = 2,
        width  = 1,
        height = 0,
    },
    -- default to nil so we can trigger ZoomModeUpdate events on start up
    zoom_mode = nil,
    DEFAULT_ZOOM_MODE = "pagewidth",
    -- for pan mode: fit to width/zoom_factor,
    -- with overlap of zoom_overlap_h % (horizontally)
    -- and zoom_overlap_v % (vertically).
    kopt_zoom_factor = 1.5,
    zoom_overlap_h = 40,
    zoom_overlap_v = 40,
    zoom_bottom_to_top = nil,  -- true for bottom-to-top
    zoom_direction_vertical = nil, -- true for column mode
    zoom_direction_settings = { -- const
        [7] = {right_to_left = false, zoom_bottom_to_top = false, zoom_direction_vertical = false},
        [6] = {right_to_left = false, zoom_bottom_to_top = false, zoom_direction_vertical = true },
        [5] = {right_to_left = false, zoom_bottom_to_top = true,  zoom_direction_vertical = false},
        [4] = {right_to_left = false, zoom_bottom_to_top = true,  zoom_direction_vertical = true },
        [3] = {right_to_left = true,  zoom_bottom_to_top = true,  zoom_direction_vertical = true },
        [2] = {right_to_left = true,  zoom_bottom_to_top = true,  zoom_direction_vertical = false},
        [1] = {right_to_left = true,  zoom_bottom_to_top = false, zoom_direction_vertical = true },
        [0] = {right_to_left = true,  zoom_bottom_to_top = false, zoom_direction_vertical = false},
    },
    current_page = 1,
    rotation = 0,
    paged_modes = { -- const
        page = _("Zoom to fit page works best with page view."),
        pageheight = _("Zoom to fit page height works best with page view."),
        contentheight = _("Zoom to fit content height works best with page view."),
        content = _("Zoom to fit content works best with page view."),
        columns = _("Zoom to fit columns works best with page view."),
    },
}

function ReaderZooming:init()
    self:registerKeyEvents()
end

function ReaderZooming:onReaderReady()
    self:setupTouchZones()
end

function ReaderZooming:setupTouchZones()
    if not Device:isTouchDevice() then return end
    local zone_fullscreen = {
        ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
    }
    -- The Gesture manager's pinch and spread go first: see Gestures:setupGesture and Gestures:gestureAction
    self.ui:registerTouchZones({
        {
            id = "paging_outward_pan",
            ges = "outward_pan",
            screen_zone = zone_fullscreen,
            handler = function(ges) return self:pinchZoomMove(ges) end,
        },
        {
            id = "paging_inward_pan",
            ges = "inward_pan",
            screen_zone = zone_fullscreen,
            handler = function(ges) return self:pinchZoomMove(ges) end,
        },
        {
            id = "paging_spread",
            ges = "spread",
            screen_zone = zone_fullscreen,
            handler = function(ges) return self:pinchZoom(ges) end,
        },
        {
            id = "paging_pinch",
            ges = "pinch",
            screen_zone = zone_fullscreen,
            handler = function(ges) return self:pinchZoom(ges) end,
        },
        {
            -- A pinch or spread lifted more slowly than a swipe
            id = "paging_two_finger_pan_release",
            ges = "two_finger_pan_release",
            screen_zone = zone_fullscreen,
            handler = function()
                if self.pinch_zoom_ges then
                    return self:pinchZoom(self.pinch_zoom_ges)
                end
            end,
        },
    })
end

function ReaderZooming:registerKeyEvents()
    if Device:hasKeyboard() then
        self.key_events = {
            ZoomIn = {
                { "Shift", Input.group.PgFwd },
                event = "Zoom",
                args = "in",
            },
            ZoomOut = {
                { "Shift", Input.group.PgBack },
                event = "Zoom",
                args = "out",
            },
            ZoomToFitPage = {
                { "A" },
                event = "SetZoomMode",
                args = "page",
            },
            ZoomToFitContent = {
                { "Shift", "A" },
                event = "SetZoomMode",
                args = "content",
            },
            ZoomToFitPageWidth = {
                { "S" },
                event = "SetZoomMode",
                args = "pagewidth",
            },
            ZoomToFitContentWidth = {
                { "Shift", "S" },
                event = "SetZoomMode",
                args = "contentwidth",
            },
            ZoomToFitPageHeight = {
                { "D" },
                event = "SetZoomMode",
                args = "pageheight",
            },
            ZoomToFitContentHeight = {
                { "Shift", "D" },
                event = "SetZoomMode",
                args = "contentheight",
            },
            ZoomManual = {
                { "Shift", "M" },
                event = "SetZoomMode",
                args = "manual",
            },
        }
    end
end

ReaderZooming.onPhysicalKeyboardConnected = ReaderZooming.registerKeyEvents

-- Conversions between genus/type combos and zoom_mode...
function ReaderZooming:mode_to_combo(zoom_mode)
    if not zoom_mode then
        zoom_mode = self.DEFAULT_ZOOM_MODE
    end

    -- Quick'n dirty zoom_mode to genus/type conversion...
    local zgenus, ztype = zoom_mode:match("^(page)(%l*)$")
    if not zgenus then
        zgenus, ztype = zoom_mode:match("^(content)(%l*)$")
    end
    if not zgenus then
        zgenus = zoom_mode
    end
    if not ztype then
        ztype = ""
    end

    local zoom_mode_genus = self.zoom_mode_to_genus[zgenus]
    local zoom_mode_type = self.zoom_mode_to_type[ztype]

    return zoom_mode_genus, zoom_mode_type
end

function ReaderZooming:combo_to_mode(zoom_mode_genus, zoom_mode_type)
    local default_genus, default_type = self:mode_to_combo(self.DEFAULT_ZOOM_MODE)
    if not zoom_mode_genus then
        zoom_mode_genus = default_genus
    end
    if not zoom_mode_type then
        zoom_mode_type = default_type
    end

    local zoom_genus = self.zoom_genus_to_mode[zoom_mode_genus]
    local zoom_type = self.zoom_type_to_mode[zoom_mode_type]

    local zoom_mode
    if zoom_genus == "page" or zoom_genus == "content" then
        zoom_mode = zoom_genus .. zoom_type
    else
        zoom_mode = zoom_genus
    end

    return zoom_mode
end

-- Update the genus/type Configurables given a specific zoom_mode...
function ReaderZooming:_updateConfigurable(zoom_mode)
    -- We may need to poke at the Configurable directly, because ReaderConfig is instantiated before us,
    -- so simply updating the DocSetting doesn't cut it...
    -- Technically ought to be conditional,
    -- because this is an optional engine feature (only if self.document.info.configurable is true).
    -- But the rest of the code (as well as most other modules) assumes this is supported on all paged engines (it is).
    local configurable = self.document.configurable

    local zoom_mode_genus, zoom_mode_type = self:mode_to_combo(zoom_mode)

    -- Configurable keys aren't prefixed, unlike the actual settings...
    configurable.zoom_mode_genus = zoom_mode_genus
    configurable.zoom_mode_type = zoom_mode_type

    return zoom_mode_genus, zoom_mode_type
end

function ReaderZooming:onReadSettings(config)
    -- If we have a composite zoom_mode stored, use that
    local zoom_mode = config:readSetting("zoom_mode")
    if zoom_mode then
        -- Validate it first
        zoom_mode = self.zoom_mode_label[zoom_mode] and zoom_mode or self.DEFAULT_ZOOM_MODE

        -- Make sure the split genus & type match, to have an up-to-date ConfigDialog...
        local zoom_mode_genus, zoom_mode_type = self:_updateConfigurable(zoom_mode)
        config:saveSetting("kopt_zoom_mode_genus", zoom_mode_genus)
        config:saveSetting("kopt_zoom_mode_type", zoom_mode_type)
    else
        -- Otherwise, build it from the split genus & type settings
        local zoom_mode_genus = config:readSetting("kopt_zoom_mode_genus")
                             or G_reader_settings:readSetting("kopt_zoom_mode_genus")
                             or 3 -- autocrop is default then pagewidth will be the default as well
        local zoom_mode_type = config:readSetting("kopt_zoom_mode_type")
                            or G_reader_settings:readSetting("kopt_zoom_mode_type")
        zoom_mode = self:combo_to_mode(zoom_mode_genus, zoom_mode_type)

        -- Validate it
        zoom_mode = self.zoom_mode_label[zoom_mode] and zoom_mode or self.DEFAULT_ZOOM_MODE
    end

    -- Import legacy zoom_factor settings
    if config:has("zoom_factor") and config:hasNot("kopt_zoom_factor") then
        config:saveSetting("kopt_zoom_factor", config:readSetting("zoom_factor"))
        self.document.configurable.zoom_factor = config:readSetting("kopt_zoom_factor")
        config:delSetting("zoom_factor")
    elseif config:has("zoom_factor") and config:has("kopt_zoom_factor") then
        config:delSetting("zoom_factor")
    end

    -- Don't stomp on normal_zoom_mode in ReaderKoptListener if we're reflowed...
    local is_reflowed = config:has("kopt_text_wrap") and config:readSetting("kopt_text_wrap") == 1

    self:setZoomMode(zoom_mode, true, is_reflowed) -- avoid informative message on load

    self.kopt_zoom_factor = config:readSetting("kopt_zoom_factor")
                            or G_reader_settings:readSetting("kopt_zoom_factor") or self.kopt_zoom_factor
    self.zoom_overlap_h = config:readSetting("kopt_zoom_overlap_h")
                            or G_reader_settings:readSetting("kopt_zoom_overlap_h") or self.zoom_overlap_h
    self.zoom_overlap_v = config:readSetting("kopt_zoom_overlap_v")
                            or G_reader_settings:readSetting("kopt_zoom_overlap_v") or self.zoom_overlap_v

    -- update zoom direction parameters
    local zoom_direction_setting = self.zoom_direction_settings[self.document.configurable.zoom_direction
                                                                or G_reader_settings:readSetting("kopt_zoom_direction") or 7]
    self.zoom_bottom_to_top = zoom_direction_setting.zoom_bottom_to_top
    self.zoom_direction_vertical = zoom_direction_setting.zoom_direction_vertical
end

function ReaderZooming:onSaveSettings()
    self.ui.doc_settings:saveSetting("zoom_mode", self.orig_zoom_mode or self.free_zoom_base_mode or self.zoom_mode)
end

function ReaderZooming:onSpread(arg, ges)
    if ges.direction == "horizontal" then
        self:genSetZoomModeCallBack("contentwidth")()
    elseif ges.direction == "vertical" then
        self:genSetZoomModeCallBack("contentheight")()
    elseif ges.direction == "diagonal" then
        self:genSetZoomModeCallBack("content")()
    end
    return true
end

function ReaderZooming:onPinch(arg, ges)
    if ges.direction == "diagonal" then
        self:genSetZoomModeCallBack("page")()
    elseif ges.direction == "horizontal" then
        self:genSetZoomModeCallBack("pagewidth")()
    elseif ges.direction == "vertical" then
        self:genSetZoomModeCallBack("pageheight")()
    end
    return true
end

-- Where the midpoint of the fingers was when a pinch or spread started, and where it is now
-- (outward_pan and spread give the start as pos, inward_pan and pinch the current point: see GestureDetector)
local function getPinchPoints(ges)
    return ges.start_pos or ges.pos, ges.end_pos or ges.pos
end

--- Zoom asked for by a pinch or spread outside page flipping mode: the current zoom times the ratio of the distances
--- between the fingers now and at the start, from the zoom of the mode we started from up to 10 times that zoom.
--- Returns it with that mode and its zoom, or nothing where this zoom does not apply.
function ReaderZooming:getPinchZoom(ges)
    -- Reflow mode only allows the "page" zoom mode
    if self.document.configurable.text_wrap == 1 or self.ui.paging.page_flipping_mode
            or not (ges.span and ges.start_span and ges.start_span > 0) then
        return
    end
    local base_mode = self.free_zoom_base_mode or self.zoom_mode
    local base_zoom = self:getZoom(self.current_page, base_mode)
    local new_zoom = math.min(self.zoom * ges.span / ges.start_span, math.max(10 * base_zoom, self.zoom))
    return math.max(new_zoom, base_zoom), base_mode, base_zoom
end

--- Fingers moving apart or together: show the page scaled as they ask, until they are lifted (see pinchZoom).
function ReaderZooming:pinchZoomMove(ges)
    local new_zoom = self:getPinchZoom(ges)
    if not new_zoom then return end
    local view = self.view
    if not self.pinch_zoom_ges then
        -- Cancel a drag or scroll that the gesture detector may have started with the first finger
        self.ui:handleEvent(Event:new("HandledAsSwipe"))
        UIManager:scheduleIn(0.5, self.checkPinchZoomPreview, self)
    end
    self.pinch_zoom_ges = ges
    local from, to = getPinchPoints(ges)
    view:setZoomPreview(new_zoom / self.zoom, from.x - view.dimen.x, from.y - view.dimen.y,
                        to.x - view.dimen.x, to.y - view.dimen.y)
    return true
end

function ReaderZooming:checkPinchZoomPreview()
    if Input.gesture_detector.contact_count > 0 then
        UIManager:scheduleIn(0.5, self.checkPinchZoomPreview, self)
    else
        -- The fingers are up, but their gesture went elsewhere (e.g., it ended as a two-finger swipe)
        self:endPinchZoomPreview()
    end
end

function ReaderZooming:endPinchZoomPreview()
    if self.pinch_zoom_ges then
        UIManager:unschedule(self.checkPinchZoomPreview)
        self.pinch_zoom_ges = nil
        self.view:setZoomPreview()
    end
end

--- Pinch or spread lifted: apply the zoom of getPinchZoom, with the page point that was under the fingers
--- at the start under them now. Pinching back to the zoom of the mode we started from returns to that mode.
function ReaderZooming:pinchZoom(ges)
    self:endPinchZoomPreview()
    local new_zoom, base_mode, base_zoom = self:getPinchZoom(ges)
    if not new_zoom then return end
    -- Cancel a drag or scroll that the gesture detector may have started with the first finger
    self.ui:handleEvent(Event:new("HandledAsSwipe"))
    local view = self.view
    local from, to = getPinchPoints(ges)
    local from_x = from.x - view.dimen.x
    local from_y = from.y - view.dimen.y
    local to_x = to.x - view.dimen.x
    local to_y = to.y - view.dimen.y
    if view.page_scroll then
        return self:pinchZoomScroll(new_zoom, base_mode, base_zoom, from_x, from_y, to_x, to_y)
    end
    if new_zoom <= base_zoom then
        if self.zoom_mode == "free" then
            self:setZoomMode(base_mode)
        end
        return true
    end

    -- Page coordinates, at the current zoom, of the point under the fingers at the start
    local page_x = view.visible_area.x + from_x - view.state.offset.x
    local page_y = view.visible_area.y + from_y - view.state.offset.y

    local old_zoom = self.zoom
    self.zoom = new_zoom
    if self.zoom_mode == "free" then
        self:setZoom()
    else
        -- Not an event, so that ReaderKoptListener keeps the base mode as its normal zoom mode
        self:onSetZoomMode("free")
    end
    local ratio = self.zoom / old_zoom -- setZoom may have lowered the zoom to fit in the cache

    -- Center the view so that this point is under the fingers now
    view:SetZoomCenter(page_x * ratio - (to_x - view.state.offset.x) + view.visible_area.w / 2,
                       page_y * ratio - (to_y - view.state.offset.y) + view.visible_area.h / 2)
    return true
end

--- pinchZoom in continuous view: the pages are drawn again from the one with the point under the fingers.
function ReaderZooming:pinchZoomScroll(new_zoom, base_mode, base_zoom, from_x, from_y, to_x, to_y)
    -- The point under the fingers at the start, on its page at zoom 1
    local pos = self.view:getScrollPagePosition({ x = from_x, y = from_y })
    if new_zoom <= base_zoom then
        if self.zoom_mode ~= "free" then
            return true
        end
        self:setZoomMode(base_mode, true)
    else
        self.zoom = new_zoom
        if self.zoom_mode == "free" then
            self:setZoom()
        else
            -- Not an event, so that ReaderKoptListener keeps the base mode as its normal zoom mode
            self:onSetZoomMode("free")
        end
    end
    if pos then
        self.ui.paging:scrollToPagePoint(pos.page, pos.x, pos.y, to_x, to_y)
    else
        -- Fingers below the last page
        self.ui:handleEvent(Event:new("InitScrollPageStates"))
    end
    return true
end

function ReaderZooming:onToggleFreeZoom(arg, ges)
    if self.zoom_mode ~= "free" then
        self.orig_zoom = self.zoom
        local xpos, ypos
        self.zoom, xpos, ypos = self:getRegionalZoomCenter(self.current_page, ges.pos)
        logger.info("zoom center", self.zoom, xpos, ypos)
        self.ui:handleEvent(Event:new("SetZoomMode", "free"))
        if xpos == nil or ypos == nil then
            xpos = ges.pos.x * self.zoom / self.orig_zoom
            ypos = ges.pos.y * self.zoom / self.orig_zoom
        end
        self.view:SetZoomCenter(xpos, ypos)
    else
        self.ui:handleEvent(Event:new("SetZoomMode", "page"))
    end
end

function ReaderZooming:onSetDimensions(dimensions)
    -- we were resized
    self.dimen = dimensions
    self:setZoom()
end

function ReaderZooming:onRestoreDimensions(dimensions)
    -- we were resized
    self.dimen = dimensions
    self:setZoom()
end

--- @note: From ReaderRotation, which was broken, and has been removed in #12658
function ReaderZooming:onRotationUpdate(rotation)
    self.rotation = rotation
    self:setZoom()
end

function ReaderZooming:onZoom(direction)
    logger.info("zoom", direction)
    if direction == "in" then
        self.zoom = self.zoom * 1.333333
    elseif direction == "out" then
        self.zoom = self.zoom * 0.75
    end
    logger.info("zoom is now at", self.zoom)
    self:onSetZoomMode("free")
    self.view:onZoomUpdate(self.zoom)
    return true
end

function ReaderZooming:onDefineZoom(btn, when_applied_callback)
    local config = self.ui.document.configurable
    local zoom_direction_setting = self.zoom_direction_settings[config.zoom_direction]
    local settings = { -- unpack the table, work on a local copy
        right_to_left = zoom_direction_setting.right_to_left,
        zoom_bottom_to_top = zoom_direction_setting.zoom_bottom_to_top,
        zoom_direction_vertical = zoom_direction_setting.zoom_direction_vertical,
    }
    local zoom_range_number = config.zoom_range_number
    local zoom_factor = config.zoom_factor
    local zoom_mode_genus = self.zoom_genus_to_mode[config.zoom_mode_genus]
    local zoom_mode_type = self.zoom_type_to_mode[config.zoom_mode_type]
    settings.zoom_overlap_h = config.zoom_overlap_h
    settings.zoom_overlap_v = config.zoom_overlap_v
    if btn == "set_zoom_overlap_h" then
        self:_zoomPanChange(_("Set horizontal overlap"), "zoom_overlap_h")
        settings.zoom_overlap_h = self.zoom_overlap_h
    elseif btn == "set_zoom_overlap_v" then
        self:_zoomPanChange(_("Set vertical overlap"), "zoom_overlap_v")
        settings.zoom_overlap_v = self.zoom_overlap_v
    end

    local zoom_mode
    if zoom_mode_genus == "page" or zoom_mode_genus == "content" then
        zoom_mode = zoom_mode_genus .. zoom_mode_type
    else
        zoom_mode = zoom_mode_genus
        self.ui:handleEvent(Event:new("SetScrollMode", false))
    end
    zoom_mode = self.zoom_mode_label[zoom_mode] and zoom_mode or self.DEFAULT_ZOOM_MODE
    settings.zoom_mode = zoom_mode

    if settings.right_to_left then
        if settings.zoom_bottom_to_top then
            config.writing_direction = 2
        else
            config.writing_direction = 1
        end
    else
        config.writing_direction = 0
    end
    settings.right_to_left = nil

    local old_zoom_mode = self.zoom_mode -- self.zoom_mode is changed in onSetZoomPan()
    if zoom_mode == "columns" or zoom_mode == "rows" then
        if btn ~= "columns" and btn ~= "rows" then
            self.ui:handleEvent(Event:new("SetZoomPan", settings, true))
            config.zoom_factor = self:setNumberOf(
                zoom_mode,
                zoom_range_number,
                zoom_mode == "columns" and settings.zoom_overlap_h or settings.zoom_overlap_v
            )
            settings.kopt_zoom_factor = config.zoom_factor
        end
    elseif zoom_mode == "manual" then
        if btn == "manual" then
            config.zoom_factor = self:getNumberOf("columns")
            settings.kopt_zoom_factor = config.zoom_factor
            -- We *want* a redraw the first time we swap to manual mode (like any other mode swap)
            self.ui:handleEvent(Event:new("SetZoomPan", settings))
        else
            self:setNumberOf("columns", zoom_factor)
            -- No redraw here, because setNumberOf already took care of it
            self.ui:handleEvent(Event:new("SetZoomPan", settings, true))
        end
    end
    self.zoom_mode = old_zoom_mode -- self.zoom_mode is updated in onSetZoomMode()
    self.ui:handleEvent(Event:new("SetZoomMode", zoom_mode))
    if btn == "columns" or btn == "rows" then
        config.zoom_range_number = self:getNumberOf(
            zoom_mode,
            btn == "columns" and settings.zoom_overlap_h or settings.zoom_overlap_v
        )
    end
    if when_applied_callback then
        -- Provided when hide_on_apply, and ConfigDialog temporarily hidden:
        -- show an InfoMessage with the values, and call when_applied_callback on dismiss
        UIManager:show(InfoMessage:new{
            text = T(_([[Zoom set to:

    mode: %1
    number of columns: %2
    number of rows: %4
    horizontal overlap: %3 %
    vertical overlap: %5 %
    zoom factor: %6]]),
                self.zoom_mode_label[zoom_mode],
                ("%.2f"):format(self:getNumberOf("columns", settings.zoom_overlap_h)),
                settings.zoom_overlap_h,
                ("%.2f"):format(self:getNumberOf("rows", settings.zoom_overlap_v)),
                settings.zoom_overlap_v,
                ("%.2f"):format(config.zoom_factor)),
            dismiss_callback = when_applied_callback,
        })
    end
end

function ReaderZooming:onSetZoomMode(new_mode)
    self.view.zoom_mode = new_mode
    if self.zoom_mode ~= new_mode then
        logger.info("setting zoom mode to", new_mode)
        -- Remember the mode free zoom starts from, to return to it and to save it instead of "free"
        if new_mode == "free" then
            self.free_zoom_base_mode = self.zoom_mode
        else
            self.free_zoom_base_mode = nil
        end
        self.ui:handleEvent(Event:new("ZoomModeUpdate", new_mode))
        self.zoom_mode = new_mode
        self:_updateConfigurable(new_mode)
        self:setZoom()
        if new_mode == "manual" then
            self.ui:handleEvent(Event:new("SetScrollMode", false))
        else
            self.ui:handleEvent(Event:new("InitScrollPageStates", new_mode))
        end
    end
end

function ReaderZooming:onPageUpdate(new_page_no)
    self.current_page = new_page_no
    self:setZoom()
end

function ReaderZooming:onReZoom(font_size)
    if self.document.is_reflowable then
        local reflowable_font_size = self.document:convertKoptToReflowableFontSize(font_size)
        self.document:layoutDocument(reflowable_font_size)
    end
    self:setZoom()
    self.ui:handleEvent(Event:new("InitScrollPageStates"))
    return true
end

function ReaderZooming:onEnterFlippingMode(zoom_mode)
    if Device:isTouchDevice() then
        self.ges_events = {
            Spread = {
                GestureRange:new{
                    ges = "spread",
                    range = Geom:new{
                        x = 0, y = 0,
                        w = Screen:getWidth(),
                        h = Screen:getHeight(),
                    }
                }
            },
            Pinch = {
                GestureRange:new{
                    ges = "pinch",
                    range = Geom:new{
                        x = 0, y = 0,
                        w = Screen:getWidth(),
                        h = Screen:getHeight(),
                    }
                }
            },
            ToggleFreeZoom = {
                GestureRange:new{
                    ges = "double_tap",
                    range = Geom:new{
                        x = 0, y = 0,
                        w = Screen:getWidth(),
                        h = Screen:getHeight(),
                    }
                }
            },
        }
    end

    self.orig_zoom_mode = self.zoom_mode
    self.orig_free_zoom = self:getFreeZoom()
    if zoom_mode == "free" then
        self.ui:handleEvent(Event:new("SetZoomMode", "page"))
    else
        self.ui:handleEvent(Event:new("SetZoomMode", zoom_mode))
    end
end

function ReaderZooming:onExitFlippingMode(zoom_mode)
    if Device:isTouchDevice() then
        self.ges_events = {}
    end
    self.orig_zoom_mode = nil
    if zoom_mode == "free" and self.orig_free_zoom then
        self:setFreeZoom(self.orig_free_zoom)
    else
        self.ui:handleEvent(Event:new("SetZoomMode", zoom_mode))
    end
    self.orig_free_zoom = nil
end

--- Returns the free zoom and the mode it started from, to come back to them with setFreeZoom;
--- nil when not in free zoom.
function ReaderZooming:getFreeZoom()
    if self.zoom_mode == "free" then
        return { zoom = self.zoom, base_mode = self.free_zoom_base_mode }
    end
end

function ReaderZooming:setFreeZoom(free_zoom)
    -- Through the base mode, which ReaderKoptListener keeps as its normal zoom mode (see pinchZoom)
    self.ui:handleEvent(Event:new("SetZoomMode", free_zoom.base_mode))
    self.zoom = free_zoom.zoom
    self:onSetZoomMode("free")
end

function ReaderZooming:getZoom(pageno, zoom_mode)
    zoom_mode = zoom_mode or self.zoom_mode
    -- check if we're in bbox mode and work on bbox if that's the case
    local zoom
    local page_size = self.ui.document:getNativePageDimensions(pageno)
    if not (zoom_mode and zoom_mode:match("^page") or self.ui.document.configurable.trim_page == 3) then
        local ubbox_dimen = self.ui.document:getUsedBBoxDimensions(pageno, 1)
        -- if bbox is larger than the native page dimension render the full page
        -- See discussion in koreader/koreader#970.
        if ubbox_dimen.w <= page_size.w and ubbox_dimen.h <= page_size.h then
            page_size = ubbox_dimen
            self.view:onBBoxUpdate(ubbox_dimen)
        else
            self.view:onBBoxUpdate(nil)
        end
    else
        -- otherwise, operate on full page
        self.view:onBBoxUpdate(nil)
    end
    -- calculate zoom value:
    local zoom_w = self.dimen.w
    local zoom_h = self.dimen.h
    if self.ui.view.footer_visible and not self.ui.view.footer.settings.reclaim_height then
        zoom_h = zoom_h - self.ui.view.footer:getHeight()
    end
    if self.rotation % 180 == 0 then
        -- No rotation or rotated by 180 degrees
        zoom_w = zoom_w / page_size.w
        zoom_h = zoom_h / page_size.h
    else
        -- rotated by 90 or 270 degrees
        zoom_w = zoom_w / page_size.h
        zoom_h = zoom_h / page_size.w
    end
    if zoom_mode == "content" or zoom_mode == "page" then
        if zoom_w < zoom_h then
            zoom = zoom_w
        else
            zoom = zoom_h
        end
    elseif zoom_mode == "contentwidth" or zoom_mode == "pagewidth" then
        zoom = zoom_w
    elseif zoom_mode == "contentheight" or zoom_mode == "pageheight" then
        zoom = zoom_h
    elseif zoom_mode == "free" then
        zoom = self.zoom
    else
        local zoom_factor = self.ui.doc_settings:readSetting("kopt_zoom_factor")
                         or G_reader_settings:readSetting("kopt_zoom_factor")
                         or self.kopt_zoom_factor
        zoom = zoom_w * zoom_factor
    end
    if zoom and zoom > 10 and not DocCache:willAccept(zoom * (self.dimen.w * self.dimen.h + 512)) then
        logger.dbg("zoom too large, adjusting")
        while not DocCache:willAccept(zoom * (self.dimen.w * self.dimen.h + 512)) do
            if zoom > 100 then
                zoom = zoom - 50
            elseif zoom > 10 then
                zoom = zoom - 5
            elseif zoom > 1 then
                zoom = zoom - 0.5
            elseif zoom > 0.1 then
                zoom = zoom - 0.05
            else
                zoom = zoom - 0.005
            end
            logger.dbg("new zoom: "..zoom)

            if zoom < 0 then return 0 end
        end
    end
    return zoom, zoom_w, zoom_h
end

function ReaderZooming:getRegionalZoomCenter(pageno, pos)
    local p_pos = self.view:getSinglePagePosition(pos)
    local page_size = self.ui.document:getNativePageDimensions(pageno)
    local pos_x = p_pos.x / page_size.w
    local pos_y = p_pos.y / page_size.h
    local block = self.ui.document:getPageBlock(pageno, pos_x, pos_y)
    local margin = self.ui.document.configurable.page_margin * Screen:getDPI()
    if block then
        local zoom = self.dimen.w / page_size.w / (block.x1 - block.x0)
        zoom = zoom/(1 + 3*margin/zoom/page_size.w)
        local xpos = (block.x0 + block.x1)/2 * zoom * page_size.w
        local ypos = p_pos.y / p_pos.zoom * zoom
        return zoom, xpos, ypos
    end
    local zoom = 2*self.dimen.w / page_size.w
    return zoom/(1 + 3*margin/zoom/page_size.w)
end

function ReaderZooming:setZoom()
    if not self.dimen then
        self.dimen = self.ui.dimen
    end
    self.zoom = self:getZoom(self.current_page)
    self.ui:handleEvent(Event:new("ZoomUpdate", self.zoom))
end

function ReaderZooming:genSetZoomModeCallBack(mode)
    return function()
        self:setZoomMode(mode)
    end
end

function ReaderZooming:setZoomMode(mode, no_warning, is_reflowed)
    if not no_warning and self.ui.view.page_scroll then
        local message
        if self.paged_modes[mode] then
            message = T(_([[
%1

In combination with continuous view (scroll mode), this can cause unexpected vertical shifts when turning pages.]]),
                        self.paged_modes[mode])
        elseif self.zoom_mode == "manual" then
            message = _([[
Manual zoom works best with page view.

Please enable page view instead of continuous view (scroll mode).]])
        end
        if message then
            UIManager:show(InfoMessage:new{text = message, timeout = 5})
        end
    end

    -- Dirty hack to prevent ReaderKoptListener from stomping on normal_zoom_mode...
    self.ui:handleEvent(Event:new("SetZoomMode", mode, is_reflowed and "koptlistener"))
    self.ui:handleEvent(Event:new("InitScrollPageStates"))
end

local function _getOverlapFactorForNum(n, overlap)
    -- Auxiliary function to "distribute" an overlap between tiles
    overlap = overlap * (n - 1) / n
    return (100 / (100 - overlap))
end

function ReaderZooming:getNumberOf(what, overlap)
    -- Number of columns (if what ~= "rows") or rows (if what == "rows")
    local zoom, zoom_w, zoom_h = self:getZoom(self.current_page)
    local zoom_factor = zoom / (what == "rows" and zoom_h or zoom_w)
    if overlap then
        overlap = (what == "rows" and self.zoom_overlap_v or self.zoom_overlap_h)
        zoom_factor = (overlap - 100 * zoom_factor) / (overlap - 100)  -- Thanks Xcas for this one...
    end
    return zoom_factor
end

function ReaderZooming:setNumberOf(what, num, overlap)
    -- Sets number of columns (if what ~= "rows") or rows (if what == "rows")
    local _, zoom_w, zoom_h = self:getZoom(self.current_page)
    local overlap_factor = overlap and _getOverlapFactorForNum(num, overlap) or 1
    local zoom_factor = num / overlap_factor
    if what == "rows" then
        zoom_factor = zoom_factor * zoom_h / zoom_w
    end
    self.ui:handleEvent(Event:new("SetZoomPan", {kopt_zoom_factor = zoom_factor}))
    return zoom_factor
end

function ReaderZooming:_zoomFactorChange(title_text, direction, precision)
    local zoom_factor, overlap = self:getNumberOf(direction)
    UIManager:show(SpinWidget:new{
        value = zoom_factor,
        value_min = 0.1,
        value_max = 10,
        value_step = 0.1,
        value_hold_step = 1,
        precision = "%.1f",
        ok_text = title_text,
        title_text = title_text,
        callback = function(spin)
            zoom_factor = spin.value
            self:setNumberOf(direction, zoom_factor, overlap)
        end
    })
end

function ReaderZooming:_zoomPanChange(text, setting)
    UIManager:show(SpinWidget:new{
        value = self[setting],
        value_min = 0,
        value_max = 90,
        value_step = 1,
        value_hold_step = 10,
        ok_text = _("Set"),
        title_text = text,
        callback = function(spin)
            self.ui:handleEvent(Event:new("SetZoomPan", {[setting] = spin.value}))
        end
    })
end

function ReaderZooming:onZoomFactorChange()
    self:_zoomFactorChange(_("Set Zoom factor"), false, "%.1f")
end

function ReaderZooming:onSetZoomPan(settings, no_redraw)
    if settings.kopt_zoom_factor then
        self.ui.doc_settings:saveSetting("kopt_zoom_factor", settings.kopt_zoom_factor)
    end
    if settings.zoom_mode then
        self.ui.doc_settings:saveSetting("zoom_mode", settings.zoom_mode)
    end
    for k, v in pairs(settings) do
        self[k] = v
        -- Configurable keys aren't prefixed...
        local configurable_key = k:gsub("^kopt_", "")
        if self.ui.document.configurable[configurable_key] then
            self.ui.document.configurable[configurable_key] = v
        end
    end
    if not no_redraw then
        self.ui:handleEvent(Event:new("RedrawCurrentPage"))
    end
end

function ReaderZooming:onBBoxUpdate()
    self:onDefineZoom()
end

function ReaderZooming:getZoomModeActions() -- for Dispatcher
    local action_toggles = {}
    for _, v in ipairs(ReaderZooming.available_zoom_modes) do
        table.insert(action_toggles, ReaderZooming.zoom_mode_label[v])
    end
    return ReaderZooming.available_zoom_modes, action_toggles
end

return ReaderZooming
