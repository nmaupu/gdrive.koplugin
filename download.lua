local ButtonDialog = require("ui/widget/buttondialog")
local Device = require("device")
local Font = require("ui/font")
local InfoMessage = require("ui/widget/infomessage")
local ProgressWidget = require("ui/widget/progresswidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local network = require("network")
local _ = require("gettext")
local T = ffiutil.template

local M = {}
local active = false
local serial = 0
local POLL_INTERVAL = 0.5

local function reserveStagingDir(dest_path)
    local parent = dest_path:match("^.*/") or "./"
    for _ = 1, 20 do
        serial = serial + 1
        local path = string.format("%s.gdrive-download-%d-%d", parent, os.time(), serial)
        if lfs.mkdir(path) then return path end
        if not lfs.attributes(path) then return nil end
    end
end

local function getWorkerToken(auth)
    if auth.access_token and auth.access_token ~= "" and os.time() < (auth.token_expiry or 0) - 60 then
        return auth.access_token
    end
    local data = network.refreshToken(auth.client_id, auth.client_secret, auth.refresh_token)
    return data and data.access_token
end

function M.start(file, dest_path, auth, on_saved)
    local function notify(text)
        UIManager:show(InfoMessage:new{ text = text, timeout = 5 })
    end

    if active then
        notify(_("A download is already running."))
        return
    end
    if not auth.client_id or auth.client_id == "" or not auth.refresh_token or auth.refresh_token == "" then
        notify(_("Setup Required"))
        return
    end

    local total = tonumber(file.size)
    local known_size = total and total > 0
    local cancelled, finished, closed = false, false, false
    local title = T(_("Downloading…\n%1"), file.name)
    local dialog = ButtonDialog:new{
        title = title,
        modal = true,
        dismissable = false,
        buttons = { { {
            text = _("Cancel"),
            callback = function() cancelled = true end,
        } } },
    }
    local close_widget = dialog.onCloseWidget
    function dialog:onCloseWidget()
        closed = true
        if not finished then cancelled = true end
        close_widget(self)
    end

    local progress
    if dialog.addWidget and dialog.getAddedWidgetAvailableWidth then
        local width = dialog:getAddedWidgetAvailableWidth()
        progress = known_size and ProgressWidget:new{
            width = width,
            height = Device.screen:scaleBySize(12),
            percentage = 0,
            not_focusable = true,
        } or TextWidget:new{
            text = T(_("Bytes downloaded: %1"), 0),
            face = Font:getFace("infofont"),
            max_width = width,
            not_focusable = true,
        }
        dialog:addWidget(progress)
    end

    local failed_message = T(_("Download failed: %1"), dest_path)
    local staging_dir = reserveStagingDir(dest_path)
    if not staging_dir then
        notify(failed_message)
        return
    end
    local body = staging_dir .. "/body"
    local done = staging_dir .. "/complete"
    local function cleanup()
        os.remove(body)
        os.remove(done)
        lfs.rmdir(staging_dir)
    end

    local pid = ffiutil.runInSubProcess(function()
        local token = getWorkerToken(auth)
        if token and network.downloadFileStream(token, file.id, body, total) then
            -- KOReader's subprocess helper does not expose a success exit code.
            local marker = io.open(done, "wb")
            if marker then marker:close() end
        end
    end)
    if not pid then
        cleanup()
        notify(failed_message)
        return
    end
    active = true
    UIManager:show(dialog)

    local previous = 0
    local function poll()
        if ffiutil.isSubProcessDone(pid) then
            finished = true
            local saved = not cancelled and lfs.attributes(done) and os.rename(body, dest_path)
            cleanup()
            active = false
            if saved and on_saved and not pcall(on_saved) then
                logger.warn("GDrive: could not remember the download folder")
            end
            if not closed then
                UIManager:close(dialog)
                if cancelled then
                    notify(_("Download cancelled."))
                elseif saved then
                    notify(T(_("File saved to:\n%1"), dest_path))
                else
                    notify(failed_message)
                end
            end
            return
        end

        if cancelled then
            -- Wait for the process to be reaped before removing files it can still write.
            ffiutil.terminateSubProcess(pid)
        else
            local bytes = lfs.attributes(body, "size") or 0
            if bytes ~= previous then
                previous = bytes
                local fraction = known_size and math.min(bytes / total, 1)
                if progress then
                    if fraction then
                        progress:setPercentage(fraction)
                    else
                        progress:setText(T(_("Bytes downloaded: %1"), bytes))
                    end
                    UIManager:setDirty(dialog, "ui", dialog.dimen)
                else
                    -- Older KOReader versions don't support embedding widgets in ButtonDialog.
                    local status = fraction and T(_("Downloaded: %1%"), math.floor(fraction * 100))
                        or T(_("Bytes downloaded: %1"), bytes)
                    dialog:setTitle(title .. "\n\n" .. status)
                end
            end
        end
        UIManager:scheduleIn(POLL_INTERVAL, poll)
    end
    UIManager:scheduleIn(POLL_INTERVAL, poll)
end

return M
