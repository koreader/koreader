describe("InkTerm plugin", function()
    local Dispatcher, InkTerm, Session, UIManager
    local real_start, started

    setup(function()
        require("commonrequire")
        package.path = "plugins/inkterm.koplugin/?.lua;" .. package.path
        Dispatcher = require("dispatcher")
        UIManager = require("ui/uimanager")
        Session = require("inkterm_session")
        InkTerm = dofile("plugins/inkterm.koplugin/main.lua")
        -- no real shells here: the screen and session specs cover those
        real_start = Session.start
        Session.start = function()
            started = started + 1
            return {
                write = function() end, read = function() return "" end, resize = function() end,
                alive = function() return true end, close = function() end,
            }
        end
    end)

    teardown(function()
        Session.start = real_start
    end)

    local function plugin(ui)
        ui = ui or {}
        ui.menu = ui.menu or { registerToMainMenu = function(self, p) self.registered = p end }
        return InkTerm:new{ ui = ui }, ui
    end

    before_each(function()
        started = 0
    end)

    after_each(function()
        for i = #UIManager._window_stack, 1, -1 do
            UIManager:close(UIManager._window_stack[i].widget)
        end
    end)

    it("is not disabled and is called inkterm", function()
        assert.is_nil(InkTerm.disabled)
        assert.are.equal("inkterm", InkTerm.name)
    end)

    it("describes itself without the deprecated name key", function()
        local meta = dofile("plugins/inkterm.koplugin/_meta.lua")
        assert.is_nil(meta.name)
        assert.are.equal("Terminal", meta.fullname)
        assert.is_truthy(meta.description and #meta.description > 20)
        assert.is_nil(meta.description:lower():find("work in progress"))
    end)

    it("registers a Dispatcher action that opens it", function()
        plugin()
        local sent
        local real_send = UIManager.sendEvent
        UIManager.sendEvent = function(_, ev) sent = ev end
        Dispatcher:execute({ inkterm_open = true })
        UIManager.sendEvent = real_send
        assert.is_truthy(sent)
        assert.are.equal("onInkTermOpen", sent.handler)
    end)

    it("adds a Terminal entry to the main menu", function()
        local p, ui = plugin()
        assert.are.equal(p, ui.menu.registered)
        local items = {}
        p:addToMainMenu(items)
        assert.are.equal("Terminal", items.inkterm.text)
        assert.are.equal("more_tools", items.inkterm.sorting_hint)
        items.inkterm.callback()
        assert.is_truthy(p:getScreen())
        assert.is_true(UIManager:isWidgetShown(p:getScreen()))
    end)

    it("opens on InkTermOpen, once", function()
        local p = plugin()
        assert.is_nil(p:getScreen())
        assert.is_true(p:handleEvent(require("ui/event"):new("InkTermOpen")))
        local screen = p:getScreen()
        assert.is_truthy(screen)
        assert.are.equal(1, started)
        p:onInkTermOpen()
        assert.are.equal(screen, p:getScreen())
        assert.are.equal(1, started)
    end)

    it("forgets the screen when it closes, and can open again", function()
        local p = plugin()
        p:onInkTermOpen()
        local first = p:getScreen()
        first:close()
        assert.is_nil(p:getScreen())
        p:onInkTermOpen()
        assert.are_not.equal(first, p:getScreen())
        assert.are.equal(2, started)
    end)

    it("answers TerminalStart when KOReader's own terminal is not there", function()
        local p = plugin()
        assert.is_true(p:onTerminalStart())
        assert.is_truthy(p:getScreen())
    end)

    it("leaves TerminalStart to KOReader's own terminal when it is there", function()
        local p = plugin({ terminal = {} })
        local handled = p:onTerminalStart()
        assert.is_falsy(handled)
        assert.is_nil(p:getScreen())
    end)

    it("starts the shell for a Kindle only on a Kindle", function()
        local Device = require("device")
        local p = plugin()
        p:onInkTermOpen()
        assert.are.equal(Device:isKindle(), p:getScreen().session_opts.is_kindle)
    end)
end)
