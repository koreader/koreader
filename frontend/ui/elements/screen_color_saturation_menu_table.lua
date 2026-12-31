local CanvasContext = require("document/canvascontext")
local Device = require("device")
local Event = require("ui/event")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local Screen = Device.screen
local T = require("ffi/util").template

local function getSaturation()
    return G_reader_settings:readSetting("color_saturation", 100)
end

local function applySaturation(value)
    if CanvasContext.color_saturation ~= value / 100 then
        CanvasContext:setColorSaturation(value / 100)
        UIManager:broadcastEvent(Event:new("ColorRenderingUpdate"))
    end
end

return {
    text_func = function()
        return T(_("Color saturation: %1 %"), getSaturation())
    end,
    help_text = _([[Adjust the color saturation of images in books.
0 % is grayscale, 100 % keeps the original colors, and higher values increase color intensity.
In PDF, DjVu and comics, this is applied on top of the document's own saturation setting.]]),
    enabled_func = Screen.isColorEnabled,
    keep_menu_open = true,
    callback = function(touchmenu_instance)
        -- Close the menu, so that the changes can be seen on the page
        touchmenu_instance:closeMenu()
        local widget = SpinWidget:new{
            title_text = _("Color saturation"),
            value = getSaturation(),
            value_min = 0,
            value_max = 200,
            value_step = 10,
            value_hold_step = 50,
            default_value = 100,
            unit = "%",
            value_updated_callback = applySaturation,
            callback = function(spin)
                G_reader_settings:saveSetting("color_saturation", spin.value)
            end,
            close_callback = function()
                -- Revert the changes, unless they have been applied
                applySaturation(getSaturation())
            end,
        }
        -- Start at the bottom of the screen, to leave most of the page visible
        widget.movable.anchor = { y = Screen:getHeight() }
        UIManager:show(widget)
    end,
}
