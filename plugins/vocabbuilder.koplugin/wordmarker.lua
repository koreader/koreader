--[[--
Marks the words saved in the vocabulary builder on the page being read.

This is a ReaderView module, for reflowable documents only.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local DB = require("db")
local Geom = require("ui/geometry")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local Utf8Proc = require("ffi/utf8proc")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local util = require("util")

local SOFT_HYPHEN = "\u{00AD}"

local WordMarker = WidgetContainer:extend{
    ui = nil,
    is_enabled_func = nil,
    delay = 0.3, -- seconds, so that turning many pages quickly stays fast
    boxes = nil, -- array of the screen boxes of the words to mark
    words = nil, -- set of the normalized saved words
    words_revision = nil,
    shown_state = nil, -- what the boxes were computed for
}

function WordMarker:init()
    self.boxes = {}
    self.update_func = function() self:update() end
end

local function normalize(word)
    return Utf8Proc.lowercase(util.fixUtf8((word:gsub(SOFT_HYPHEN, "")), "?"))
end

function WordMarker:loadWords()
    if self.words_revision == DB.revision then return end
    self.words = {}
    for _, word in ipairs(DB:selectAllWords()) do
        self.words[normalize(word)] = true
    end
    self.words_revision = DB.revision
end

-- Anything that can change which words are on screen, or where they are.
-- We can't rely on "DocumentRerendered" for that: it isn't sent with partial rerenderings.
function WordMarker:getState()
    local document = self.ui.document
    return table.concat({
        self.ui.view.view_mode,
        document:getCurrentPos(),
        document:getVisiblePageCount(),
        document:getDocumentRenderingHash(true),
        document:getPartialRerenderingsCount(),
        DB.revision,
    }, "|")
end

function WordMarker:paintTo(bb, x, y)
    if not self.is_enabled_func() then
        self:stop()
        return
    end
    local state = self:getState()
    if state ~= self.shown_state then
        -- Show the page first: looking for words may take a while on slow devices.
        self:stop()
        self.shown_state = state
        UIManager:scheduleIn(self.delay, self.update_func)
        return
    end
    local dash, thickness = Size.margin.fine_tune, Size.line.thick
    local view = self.ui.view
    -- View modules are painted after the status bar, which may hide some text.
    local max_y = self.ui.dimen.h - (view.footer_visible and view.footer:getHeight() or 0) - thickness
    for _, box in ipairs(self.boxes) do
        local line_y = box.y + box.h - 2 * thickness
        if line_y <= max_y then
            for line_x = 0, box.w - 1, 2 * dash do
                bb:paintRect(x + box.x + line_x, y + line_y, math.min(dash, box.w - line_x), thickness, Blitbuffer.COLOR_GRAY_5)
            end
        end
    end
end

function WordMarker:update()
    self.shown_state = self:getState()
    self:loadWords()
    self.boxes = next(self.words) and self:findBoxes() or {}
    if #self.boxes > 0 then
        UIManager:setDirty(self.ui, "ui", Geom.boundingBox(self.boxes))
    end
end

-- Splits an XPointer into its node and its offset in this node, in characters
local function splitXPointer(xp)
    local node, offset = xp:match("^(.*)%.(%d+)$")
    return node, tonumber(offset)
end

function WordMarker:findBoxes()
    local document = self.ui.document
    local boxes = {}
    local screen = self.ui.dimen
    -- In scroll mode, the view usually ends in the middle of the next page.
    local nb_pages = self.ui.view.view_mode == "page" and document:getVisiblePageNumberCount() or 2
    local next_page = document:getCurrentPage() + nb_pages
    local end_xp = next_page <= document:getPageCount() and document:getPageXPointer(next_page)
    local node, chars
    local word_end = document:getNextVisibleWordEnd(document:getXPointer())
    while word_end do
        local word_start = document:getPrevVisibleWordStart(word_end)
        if end_xp and document:compareXPointers(word_start, end_xp) ~= 1 then break end
        local start_node, start_offset = splitXPointer(word_start)
        local end_node, end_offset = splitXPointer(word_end)
        if start_node and start_node == end_node then
            if node ~= start_node then
                -- Don't use getTextFromXPointers(): it would clear any highlight made by the engine.
                node = start_node
                chars = util.splitToChars(document:getTextFromXPointer(word_start))
            end
            if self.words[normalize(table.concat(chars, "", start_offset + 1, end_offset))] then
                for _, box in ipairs(document:getScreenBoxesFromPositions(word_start, word_end, true)) do
                    if box.w > 0 and box.h > 0 and box:intersectWith(screen) then
                        table.insert(boxes, box)
                    end
                end
            end
        end
        word_end = document:getNextVisibleWordEnd(word_end)
    end
    return boxes
end

function WordMarker:stop()
    UIManager:unschedule(self.update_func)
    self.boxes = {}
    self.shown_state = nil
end

return WordMarker
