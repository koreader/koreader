--[[
Emulator check for "Send books over Wi-Fi" (run with tools/khome-tests/emu.sh):

    tools/khome-tests/emu.sh -o /tmp/transfer-shots \
        -e KHOME_TRANSFER_DIR=/tmp/transfer-books -e KHOME_TRANSFER_WAIT=20 \
        tools/khome-tests/emu/transfer_screen.lua

Shows the screen directly (it doesn't need the menu entry), writes the address,
the full link and the folder to $KHOME_EMU_OUT/transfer_info.txt so another process
(tools/khome-tests/test_transfer_http.sh) can upload to it, waits, then takes a
second screenshot that should list what arrived. Also shoots the "Wi-Fi is off" state.

The link in transfer_info.txt carries this throwaway session's code: test use only.
--]]
package.path = "plugins/khome.koplugin/?.lua;" .. package.path
local UIManager = require("ui/uimanager")
local TransferScreen = require("khome_transfer_screen")

local out_dir = os.getenv("KHOME_EMU_OUT") or "."
local dir = os.getenv("KHOME_TRANSFER_DIR") or (out_dir .. "/books")
os.execute('mkdir -p "' .. dir .. '"')

-- A fresh emulator profile greets with a few notices; clear them so only our screen shows.
wait(1)
for i = #UIManager._window_stack, 1, -1 do
    local widget = UIManager._window_stack[i].widget
    if widget ~= ui() then UIManager:close(widget) end
end
wait(0.3)

-- 1. Wi-Fi off
local offline = TransferScreen:new{
    dir = dir,
    net = {
        isOnline = function() return false end,
        localIP = function() return nil end,
        turnOn = function() end,
    },
}
UIManager:show(offline)
shot("transfer_offline")
UIManager:close(offline)
wait(0.3)

-- 2. Ready (address as it would look on a home network, for the screenshot only)
local demo = TransferScreen:new{ dir = dir, ip = "192.168.1.23", port = tonumber(os.getenv("KHOME_TRANSFER_PORT")) }
UIManager:show(demo)
shot("transfer_ready_demo")
-- …and with a list, as the screen's own events would build it.
demo:onTransferEvent("done", { name = "Pride and Prejudice.epub" })
demo:onTransferEvent("done", { name = "A very long title that will not fit on one line of this screen whatever happens.pdf" })
demo:onTransferEvent("failed", { name = "Broken upload.cbz" })
demo:onTransferEvent("done", { name = "三体.epub" })
demo:onTransferEvent("start", { name = "Big comic.cbz", size = 100 })
demo:onTransferEvent("progress", { name = "Big comic.cbz", size = 100, received = 45 })
wait(0.5)
shot("transfer_list_demo")
for i = 1, 12 do demo:onTransferEvent("done", { name = "Book " .. i .. ".epub" }) end
wait(0.5)
shot("transfer_list_full_demo")
UIManager:close(demo)
wait(0.3)

-- 3. The real thing, reachable from this machine
local screen = TransferScreen:new{ dir = dir, ip = os.getenv("KHOME_TRANSFER_IP"), port = tonumber(os.getenv("KHOME_TRANSFER_PORT")) }
UIManager:show(screen)
assert(screen.service, "the transfer service did not start")
shot("transfer_ready")
local info = assert(io.open(out_dir .. "/transfer_info.txt.tmp", "w"))
info:write("address=", screen.service.address, "\n")
info:write("local=http://127.0.0.1:", screen.service.port, "\n")
info:write("url=", screen.service.url, "\n")
info:write("code=", screen.service.code, "\n")
info:write("dir=", dir, "\n")
info:close()
os.rename(out_dir .. "/transfer_info.txt.tmp", out_dir .. "/transfer_info.txt")

local seconds = tonumber(os.getenv("KHOME_TRANSFER_WAIT")) or 0
local waited = 0
while waited < seconds and not io.open(out_dir .. "/transfer_done", "r") do
    wait(0.5)
    waited = waited + 0.5
end
shot("transfer_received")

-- 4. Closing the screen stops the server.
local port = screen.service.port
tap(0.5, 0.95) -- the Done button
assert(screen.closed, "Done did not close the screen")
assert(screen.service == nil, "the server is still referenced after closing")
local probe = require("socket").tcp()
probe:settimeout(1)
assert(not probe:connect("127.0.0.1", port), "the port is still open after closing")
probe:close()
shot("transfer_closed")
os.remove(out_dir .. "/transfer_info.txt")
os.remove(out_dir .. "/transfer_done")
