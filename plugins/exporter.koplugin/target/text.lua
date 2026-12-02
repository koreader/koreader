local T = require("ffi/util").template
local _ = require("gettext")

local TextExporter = require("base"):new{
    name = "text",
    title = _("Text"),
    extension = "txt",
    mimetype = "text/plain",
}

function TextExporter:genTargetSubMenu()
    return {
        self:genExportToMenuItem(),
        -- separator
        self:genCloudStorageMenuItem(),
        self:genDeleteFileMenuItem(),
        -- separator
        self:genToggleMenuItem(_("Overwrite export file"), "overwrite_export_file"),
    }
end

local function format(booknotes)
    local tbl = {}

    -- Use wide_space to avoid crengine to treat it specially.
    local wide_space = "\227\128\128"

    if booknotes.title then
        table.insert(tbl, wide_space .. booknotes.title)
        table.insert(tbl, wide_space)
    end
    for ___, entry in ipairs(booknotes) do
        for ____, clipping in ipairs(entry) do
            if clipping.chapter then
                table.insert(tbl, wide_space .. clipping.chapter)
                table.insert(tbl, wide_space)
            end
            local text = T(_("-- Page: %1, added on %2\n"), clipping.page, os.date("%c", clipping.time))
            table.insert(tbl, wide_space .. wide_space .. text)
            if clipping.text then
                table.insert(tbl, clipping.text)
            end
            if clipping.note then
                table.insert(tbl, "\n---\n" .. clipping.note)
            end
            if clipping.image then
                table.insert(tbl, _("<An image>"))
            end
            table.insert(tbl, "-=-=-=-=-=-")
        end
    end
    -- Terminate the last separator line and leave a blank line, so that the next
    -- book (or the next export, when appending) doesn't start on the same line.
    table.insert(tbl, "\n")
    return table.concat(tbl, "\n")
end

function TextExporter:export(t)
    local path = self:getFilePath(t)
    local file = io.open(path, self.settings.overwrite_export_file and "w" or "a")
    if not file then return false end
    for __, booknotes in ipairs(t) do
        file:write(format(booknotes))
    end
    file:close()
    return true
end

function TextExporter:share(t)
    local content = format(t)
    self:shareText(content)
end

return TextExporter
