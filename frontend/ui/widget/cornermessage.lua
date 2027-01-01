--[[--
Widget that displays a short informational message as plain text in the
bottom-right corner of the screen, without a frame or background.

Unlike @{ui/widget/infomessage|InfoMessage}, which is centred and boxed, this
is meant for transient status notices that should not cover the page being
read. The text is right-aligned and sits tight against the corner, and taps
pass through to whatever is underneath.

Only one message is shown at a time: showing a new one clears the previous one
first, so two notices never paint over each other.

Example:

    local CornerMessage = require("ui/widget/cornermessage")
    local UIManager = require("ui/uimanager")
    UIManager:show(CornerMessage:new{
        text = _("Scanning for networks…"),
        timeout = 4,
    })
]]

local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")

local Screen = Device.screen

local CornerMessage = InputContainer:extend{
    text = "",
    face = nil,
    timeout = nil, -- in seconds; nil means it stays until closed
    margin = nil, -- defaults to Size.margin.small
    width_factor = nil, -- defaults to the full screen width
    alignment = "right",
    honor_silent_mode = true,
    toast = true, -- never block input, let events reach the page underneath
}

local current_message

function CornerMessage:init()
    if current_message and current_message ~= self then
        local previous = current_message
        current_message = nil
        UIManager:close(previous)
        -- Text ghosts badly on e-ink: clear the old spot before the new text
        -- lands on the same pixels.
        if previous.dimen then
            UIManager:setDirty(nil, "flashui", previous.dimen)
            UIManager:forceRePaint()
        end
    end
    current_message = self
    self.text = self.text or ""

    if not self.face then
        self.face = Font:getFace("infofont")
    end

    -- Size the box to the text so short notices stay on one line, with a
    -- little headroom for the renderer's metrics.
    local margin = self.margin or Size.margin.small
    local max_width = math.floor(Screen:getWidth() * (self.width_factor or 1.0)) - 2 * margin
    local plain_text = self.text:gsub("<[^>]*>", "")
    local measure = TextWidget:new{ text = plain_text, face = self.face }
    local measured_w = measure:getSize().w
    measure:free()
    local width = math.max(1, math.min(math.ceil(measured_w * 1.25) + Screen:scaleBySize(4), max_width))

    local text_widget = TextBoxWidget:new{
        text = plain_text,
        face = self.face,
        width = width,
        alignment = self.alignment,
        alignment_strict = true,
        -- A little extra leading keeps the tops of tall glyphs inside the
        -- widget's own buffer, where the default line box can clip them.
        line_height = 0.5,
    }
    local size = text_widget:getSize()
    self.text_x = Screen:getWidth() - size.w - margin
    self.text_y = Screen:getHeight() - size.h - margin
    -- Extend the repaint region above the text as well; on e-ink the top row
    -- of a glyph can otherwise be left unrefreshed and look sliced off.
    local pad_top = Screen:scaleBySize(6)
    self.dimen = Geom:new{
        x = self.text_x,
        y = self.text_y - pad_top,
        w = size.w,
        h = size.h + pad_top,
    }
    self[1] = text_widget

    if Device:isTouchDevice() then
        self.ges_events = {
            TapClose = {
                GestureRange:new{
                    ges = "tap",
                    range = function() return self.dimen end,
                },
            },
        }
    end
end

-- UIManager paints a widget at the offset it was shown with (0, 0 by default).
-- Paint at our own corner position instead.
function CornerMessage:paintTo(bb, x, y)
    self[1]:paintTo(bb, self.text_x, self.text_y)
end

function CornerMessage:onShow()
    -- Callers show us without a refresh type, so mark our own region dirty.
    -- Without this, a partial repaint can leave the top row of the text
    -- unrefreshed, which looks like the first letter is sliced off.
    UIManager:setDirty(self, function() return "flashui", self.dimen end)
    if self.timeout and self.timeout > 0 and not self._timeout_func then
        self._timeout_func = function()
            self._timeout_func = nil
            UIManager:close(self)
        end
        UIManager:scheduleIn(self.timeout, self._timeout_func)
    end
end

function CornerMessage:onTapClose()
    UIManager:close(self)
    -- Let the tap reach the page underneath as well.
    return false
end

function CornerMessage:onCloseWidget()
    if current_message == self then
        current_message = nil
    end
    if self._timeout_func then
        UIManager:unschedule(self._timeout_func)
        self._timeout_func = nil
    end
    if self.dimen then
        UIManager:setDirty(nil, function() return "ui", self.dimen end)
    end
end

return CornerMessage
