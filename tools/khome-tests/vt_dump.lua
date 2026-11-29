-- Feeds a file of raw terminal output to InkTerm's VT engine and prints the screen.
-- Usage: luajit vt_dump.lua <plugin_dir> <rows> <cols> <bytes_file> [chunk]
package.path = arg[1] .. "/?.lua;" .. package.path
local VT = require("vt")
local rows, cols = tonumber(arg[2]), tonumber(arg[3])
local f = assert(io.open(arg[4], "rb"))
local data = f:read("*a")
f:close()
local replies = {}
local vt = VT.new(rows, cols, { reply = function(s) table.insert(replies, s) end })
-- feed in small chunks to exercise sequences split across reads
local chunk = tonumber(arg[5] or "7")
for i = 1, #data, chunk do vt:write(data:sub(i, i + chunk - 1)) end
local out = {}
for r = 1, rows do
    local attrs = {}
    for c = 1, cols do
        local ch, a = vt:cell(r, c)
        if ch ~= " " then
            local flags = ""
            if bit.band(a, VT.BOLD) ~= 0 then flags = flags .. "b" end
            if bit.band(a, VT.UNDERLINE) ~= 0 then flags = flags .. "u" end
            if bit.band(a, VT.REVERSE) ~= 0 then flags = flags .. "r" end
            if flags ~= "" then attrs[#attrs + 1] = c .. flags end
        end
    end
    out[#out + 1] = vt:lineText(r) .. "\t" .. table.concat(attrs, ",")
end
out[#out + 1] = string.format("cursor %d %d", vt.cur_r, math.min(vt.cur_c, cols))
out[#out + 1] = "replies " .. table.concat(replies, ""):gsub("\27", "ESC")
io.write(table.concat(out, "\n"), "\n")
