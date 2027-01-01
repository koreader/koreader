local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiUtil = require("ffi/util")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local Cloud = WidgetContainer:extend{
    name = "cloudstorage",
    title = _("Cloud storage"),
    settings_file = DataStorage:getSettingsDir() .. "/cloudstorage.lua",
    settings = nil,
    servers = nil, -- user servers (array)
    providers = nil, -- cloud providers (hash table); must provide at least .config, .run, .listFolder
    updated = nil,
}

function Cloud:init()
    self:getProviders()
    self:loadSettings()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    self.ui.folder_shortcuts.registerShortcut({
        provider = Cloud.name,
        name = _("Cloud storage download folder"),
        get = function()
            self:loadSettings()
            return self:getDownloadDir()
        end,
        set = function(path)
            self.settings:saveSetting("download_dir", path)
            self.updated = true
        end,
    })
    self.ui.folder_shortcuts.registerShortcut({
        provider = "cloudstorage_upload",
        name = _("Cloud storage upload folder"),
        get = function()
            self:loadSettings()
            return self.settings:readSetting("upload_dir") or filemanagerutil.getHomeFolder()
        end,
        set = function(path)
            self.settings:saveSetting("upload_dir", path)
            self.updated = true
        end,
    })
end

function Cloud:getProviders()
    if not Cloud.providers then
        Cloud.providers = {}
        util.findFiles(self.path .. "/providers", function(fullpath, filename)
            if filename:match("%.lua$") then
                local ok, provider = pcall(dofile, fullpath)
                if ok and next(provider) and provider.name and provider.config and provider.run and provider.listFolder then
                    Cloud.providers[filename:sub(1, -5)] = provider
                end
            end
        end, false)
    end
end

function Cloud:loadSettings()
    if not Cloud.settings then
        Cloud.settings = LuaSettings:open(self.settings_file)
        if not next(Cloud.settings.data) then
            self.updated = true -- first run, force flush
        end
    end
    self.servers = Cloud.settings:readSetting("cs_servers", {})
end

function Cloud:getDownloadDir()
    return self.settings:readSetting("download_dir") or self.ui.folder_shortcuts:expandPath("%D%")
end

function Cloud:onFlushSettings()
    if self.updated then
        Cloud.settings:flush()
        self.updated = nil
    end
end

function Cloud:onDispatcherRegisterActions()
    Dispatcher:registerAction("cloudstorage", { category="none", event="ShowCloudStorageList", title=self.title, general=true })
end

function Cloud:addToMainMenu(menu_items)
    menu_items.cloudstorage = {
        text = self.title,
        callback = function()
            self:onShowCloudStorageList()
        end,
    }
end

function Cloud:onShowCloudStorageList(caller_choose_folder_callback)
    local base
    local CloudStorage = require("cloudstorage")
    base = CloudStorage:new{
        title = self.title,
        subtitle = "",
        settings = self.settings,
        servers = self.servers,
        providers = self.providers,
        _manager = self,
        -- external modules can call the plugin to choose the remote folder
        -- see CloudStorage:showFolderChooseDialog() for details of calling the callback
        caller_choose_folder_callback = caller_choose_folder_callback,
        close_callback = function()
            if not caller_choose_folder_callback then
                if base.choose_folder_callback then
                    -- keep open after choosing a remote folder for our "Sync folder"
                    base:init(true)
                    UIManager:show(base)
                else
                    local download_dir = self:getDownloadDir()
                    local fc = self.ui.file_chooser
                    if fc and fc.path == download_dir then
                        fc:refreshPath()
                    end
                end
            end
        end,
    }
    for _, provider in pairs(self.providers) do
        provider.base = base
    end
    base:show()
end

function Cloud:uploadFile(server, file_path, success_callback, failure_callback)
    local provider = server and server.type and self.providers[server.type]
    if not provider then return end
    provider.base = util.tableDeepCopy(server)
    provider.run(function()
        local code_response = provider.uploadFile(server.url, file_path, nil, true) -- overwrite
        if type(code_response) == "number" and code_response >= 200 and code_response < 300 then
            if success_callback then
                success_callback()
            end
        else
            if failure_callback then
                failure_callback()
            end
        end
    end)
end

function Cloud:stopPlugin()
    Cloud.providers = nil
end

-- cloud sync (Statistics, Vocabulary builder)

function Cloud:getServerNameType(server)
    local provider = server and server.type and self.providers[server.type]
    return provider and string.format("%s (%s)", server.name, provider.name)
end

function Cloud.getReadablePath(server)
    local url = server and server.url
    if url then
        url = util.stringStartsWith(url, "/") and url:sub(2) or url
        url = util.urlDecode(url) or url
        url = util.stringEndsWith(url, "/") and url or url .. "/"
        url = server.type == "dropbox" and "/" .. url
            or (server.address:sub(-1) == "/" and server.address or server.address .. "/") .. url
        url = url:sub(-2) == "//" and url:sub(1, -2) or url
    end
    return url
end

-- The network steps of a sync run in a subprocess, so that a slow or unreachable server
-- never blocks the UI (a WebDAV request may wait up to socketutil.FILE_TOTAL_TIMEOUT).
-- `step` runs in the subprocess and returns a string, `on_done(result, err)` runs in the
-- main process.
local SYNC_POLL_INTERVAL = 0.5 -- seconds
local SYNC_STEP_TIMEOUT = 120 -- seconds, a step taking longer is killed
local SYNC_MAX_TRIES = 5 -- If-Match retries

local function collectSubprocess(pid)
    if not ffiUtil.isSubProcessDone(pid) then
        UIManager:scheduleIn(1, function() collectSubprocess(pid) end)
    end
end

local function runSyncStep(step, on_done)
    local pid, parent_read_fd = ffiUtil.runInSubProcess(function(_pid, child_write_fd)
        local ok, result = pcall(step)
        ffiUtil.writeToFD(child_write_fd, ok and tostring(result) or "", true)
    end, true)
    if not pid then
        on_done(nil, parent_read_fd)
        return
    end
    local start_time = os.time()
    local function check()
        local done = ffiUtil.isSubProcessDone(pid)
        if done or ffiUtil.getNonBlockingReadSize(parent_read_fd) ~= 0 then
            local result = ffiUtil.readAllFromFD(parent_read_fd)
            if not done then
                collectSubprocess(pid)
            end
            if result == nil or result == "" then
                on_done(nil, "subprocess returned no result")
            else
                on_done(result)
            end
        elseif os.time() - start_time > SYNC_STEP_TIMEOUT then
            ffiUtil.terminateSubProcess(pid)
            collectSubprocess(pid)
            ffiUtil.readAllFromFD(parent_read_fd)
            on_done(nil, "timeout")
        else
            UIManager:scheduleIn(SYNC_POLL_INTERVAL, check)
        end
    end
    UIManager:scheduleIn(SYNC_POLL_INTERVAL, check)
end

-- Download, merge (sync_cb, in the main process), upload a snapshot of the merged file.
function Cloud.runSync(provider, server, file_path, sync_cb, is_silent)
    local file_name = ffiUtil.basename(file_path)
    local income_file_path = file_path .. ".temp" -- file downloaded from server
    local cached_file_path = file_path .. ".sync" -- file uploaded to server last time
    -- The merged file is uploaded from a copy with the same name, so that a local file
    -- changed during the upload (the statistics database) is never sent half-written.
    local snapshot_dir = DataStorage:getDataDir() .. "/cache/cloudsync-" .. os.time() .. "-" .. math.random(1e6)
    local snapshot_path = snapshot_dir .. "/" .. file_name
    local fail_msg = _("Something went wrong when syncing, please check your network connection and try again later.")
    local tries = 0
    local function finish(ok, msg)
        os.remove(income_file_path)
        os.remove(snapshot_path)
        os.remove(snapshot_dir)
        if ok then
            if not is_silent then
                UIManager:show(Notification:new{
                    text = _("Successfully synchronized."),
                    timeout = 2,
                })
            end
        elseif is_silent then
            -- nobody is watching: log it
            logger.warn("cloud sync failed:", msg or fail_msg)
        else
            UIManager:show(InfoMessage:new{
                text = fail_msg,
                timeout = 3,
            })
            logger.warn("cloud sync failed:", msg)
        end
    end
    local download
    local function upload(etag)
        runSyncStep(function()
            return tostring(provider.uploadFile(server.url, snapshot_path, etag, true) or 412) -- FTP returns nil if failed
        end, function(result, err)
            local code_response = tonumber(result)
            if code_response == 412 and tries < SYNC_MAX_TRIES then
                download()
            elseif code_response and code_response >= 200 and code_response < 300 then
                os.remove(cached_file_path)
                ffiUtil.copyFile(snapshot_path, cached_file_path)
                finish(true)
            else
                finish(false, "upload: " .. tostring(result or err))
            end
        end)
    end
    download = function()
        tries = tries + 1
        os.remove(income_file_path)
        runSyncStep(function()
            local code, etag = provider.downloadFile(server.url.."/"..file_name, income_file_path)
            return tostring(code) .. "\t" .. (etag or "")
        end, function(result, err)
            local code_response, etag = (result or ""):match("^([^\t]*)\t(.*)$")
            code_response = tonumber(code_response)
            if etag == "" then etag = nil end
            if code_response ~= 200 and code_response ~= 404
                and not (server.type == "dropbox" and code_response == 409)
                and not (server.type == "ftp" and code_response == 550)
            then
                finish(false, "download: " .. tostring(result and result:match("^[^\t]*") or err))
                return
            end
            local ok, cb_return = pcall(sync_cb, file_path, cached_file_path, income_file_path)
            if not ok or not cb_return then
                if not ok then logger.err("sync service callback failed:", cb_return) end
                finish(false, "merge")
                return
            end
            util.makePath(snapshot_dir)
            ffiUtil.copyFile(file_path, snapshot_path)
            upload(etag)
        end)
    end
    download()
end

-- Former SyncService https://github.com/koreader/koreader/pull/9709
-- Prepares three files for sync_cb to call to do the actual syncing:
-- * local_file (one that is being used)
-- * income_file (one that has just been downloaded from Cloud to be merged, then to be deleted)
-- * cached_file (the one that was uploaded in the previous round of syncing)
--
-- How it works:
--
-- If we simply merge the local file with the income file (ignore duplicates), then items that have been deleted locally
-- but not remotely (on other devices) will re-emerge in the result file. The same goes for items deleted remotely but
-- not locally. To avoid this, we first need to delete them from both the income file and local file.
--
-- The problem is how to identify them, and that is when the cached file comes into play.
-- The cached file represents what local and remote agreed on previously (was identical to local and remote after being uploaded
-- the previous round), by comparing it with local file, items no longer in local file are ones being recently deleted.
-- The same applies to income file. Then we can delete them from both local and income files to be ready for merging. (The actual
-- deletion and merging procedures happen in sync_cb as users of this service will have different file specifications)
--
-- After merging, the income file is no longer needed and is deleted. The local file is uploaded and then a copy of it is saved
-- and renamed to replace the old cached file (thus the naming). The cached file stays (in the same folder) till being replaced
-- in the next round.
--
-- `is_silent` suppresses both the failure message and the success notification, so a caller can run
-- a sync the user did not ask for without interrupting what they are doing.
function Cloud:sync(server, file_path, sync_cb, is_silent, caller_pre_callback)
    local provider = server and server.type and self.providers[server.type]
    if not provider then return end
    provider.base = util.tableDeepCopy(server)
    provider.run(function()
        if caller_pre_callback then
            caller_pre_callback()
        end
        UIManager:nextTick(function()
            Cloud.runSync(provider, server, file_path, sync_cb, is_silent)
        end)
    end)
end

return Cloud
