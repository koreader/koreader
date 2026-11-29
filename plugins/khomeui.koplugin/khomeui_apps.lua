--[[
The Apps tab. This file is a placeholder: replace its body with the real screen.

It is self-contained on purpose: build the screen from khomekit (see the header of
khomekit.lua) and keep the Shell:registerTab call at the bottom.
--]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")

local Kit = require("khomekit")
local Shell = require("khomeui_shell")

local Apps = {}

function Apps.build(shell, width, height)
    local pad = Kit.pad()
    return CenterContainer:new{
        dimen = Geom:new{ w = width, h = height },
        VerticalGroup:new{
            align = "center",
            Kit.icon("apps", Kit.touch_size()),
            VerticalSpan:new{ width = pad },
            Kit.text(_("Apps"), "title"),
            VerticalSpan:new{ width = pad },
            Kit.text(_("Apps are coming soon."), "body", { wrap = true, align = "center", width = width - 6 * pad }),
        },
    }
end

Shell:registerTab{
    id = "apps",
    title = _("Apps"),
    icon = "apps",
    order = 40,
    build = Apps.build,
}

return Apps
