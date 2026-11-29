--[[
khome's interface with no books at all: the first-run Home and the empty Library.

    mkdir -p /tmp/khomeui-empty
    tools/khome-tests/emu.sh -o /tmp/khomeui-shots -e KHOME_LIBRARY_DIR=/tmp/khomeui-empty \
        tools/khome-tests/emu/khomeui_empty.lua /tmp/khomeui-empty
--]]
local function load_helpers()
    local dir = os.getenv("KHOME_EMU_SCRIPT"):match("(.*)/")
    local chunk = assert(loadfile(dir .. "/khomeui_common.lua"))
    setfenv(chunk, getfenv(2))
    return chunk()
end
local H = load_helpers().start()
H.waitForLibrary()
assert(#H.Books.Library.books == 0, "this script wants an empty library folder")
wait(1)
shot("home_empty")
H.tapTab(2)
wait(1)
shot("library_empty")
-- "Visit the store" on the empty Home goes to the Store tab.
H.tapTab(1)
local buttons = H.find(H.shell[1], function(w) return rawget(w, "text") == "Visit the store" end)
assert(#buttons == 1, "the empty Home should offer the store")
tap(H.centre(buttons[1]))
assert(H.shell.current == "store", "Visit the store should open the Store tab")
