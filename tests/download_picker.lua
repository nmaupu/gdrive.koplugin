-- Run from the plugin root: nvim --headless --clean -l tests/download_picker.lua
package.path = './?.lua;' .. package.path
local dir = vim.fn.tempname()
local default = dir .. '/default'
local chosen = dir .. '/chosen'
vim.fn.mkdir(default, 'p')
vim.fn.mkdir(chosen, 'p')
local credentials = dir .. '/gdrive/accounts/default'
vim.fn.mkdir(credentials, 'p')
vim.fn.writefile({ '{"installed":{"client_id":"client","client_secret":"secret"}}' }, credentials .. '/client_id.json')
vim.fn.writefile({ 'token' }, credentials .. '/refresh_token.txt')
local shown, started, on_saved, saved
local widget = { new = function(_, params) return params end }
local deps = {
    gettext = function(s) return s end,
    json = vim.json,
    datastorage = { getFullDataDir = function() return dir end },
    ['ui/widget/container/widgetcontainer'] = { extend = function(_, class) return class end },
    ['ui/widget/buttondialog'] = { new = function(_, params)
        params.setTitle = function(self, title) self.title = title end
        return params
    end },
    ['ui/widget/confirmbox'] = widget,
    ['ui/widget/infomessage'] = widget,
    ['ui/widget/menu'] = widget,
    ['ui/widget/pathchooser'] = {
        new = widget.new,
        genItemTableFromPath = function(_, path) return { { text = '..', path = path .. '/..' } } end,
        onMenuSelect = function(picker, item) picker.path = item.path end,
    },
    ['ui/widget/inputdialog'] = { new = function(_, params)
        params.getInputText = function(self) return self.input end
        params.onShowKeyboard = function() end
        return params
    end },
    ['ui/uimanager'] = { show = function(_, w) shown = w end, close = function() end },
    ['libs/libkoreader-lfs'] = { attributes = function(p, key)
        local attr = vim.uv.fs_stat(p)
        if key == 'mode' then return attr and attr.type end
        return attr
    end },
    ['ffi/util'] = { template = function(s, ...)
        local values = { ... }
        return (s:gsub('%%(%d)', function(i) return tostring(values[tonumber(i)]) end))
    end },
    util = { makePath = function(path)
        local ok = pcall(vim.fn.mkdir, path, 'p')
        return ok and vim.uv.fs_stat(path) ~= nil
    end },
    download = { start = function(file, path, _, callback)
        assert(file.id == 'book')
        table.insert(started, path)
        on_saved = callback
    end },
}
for _, name in ipairs({ 'frontend/docsettings', 'annotations', 'gdrive_sync', 'progress' }) do
    deps[name] = {}
end
for name, dep in pairs(deps) do package.loaded[name] = dep end

local function press(dialog, label)
    for _, row in ipairs(dialog.buttons or {}) do
        for _, button in ipairs(row) do
            if button.text == label then
                button.callback()
                return
            end
        end
    end
    error('No ' .. label .. ' button in the download dialog')
end

local function run()
    started = {}
    local gdrive = require('main')
    saved = { download_dir = default }
    _G.G_reader_settings = {
        readSetting = function() return saved end,
        saveSetting = function(_, _, value) saved = vim.deepcopy(value) end,
    }
    gdrive.ui = { menu = { registerToMainMenu = function() end } }
    gdrive:init()
    local file = { id = 'book', name = 'book.epub' }
    gdrive:download(file)
    local dialog = assert(shown)
    assert(dialog.title and dialog.title:find(default, 1, true) and #started == 0,
        'the download dialog must show the default folder without starting a download')
    press(dialog, 'Choose folder')
    local picker = assert(shown)
    assert(picker.path == default and picker.select_directory and not picker.select_file,
        'the native picker must start in the configured default and only select folders')
    assert(#started == 0)
    picker.onConfirm(chosen)
    assert(dialog.title:find(chosen, 1, true) and #started == 0, 'folder choice must update only the pending destination')
    assert(gdrive.settings.download_dir == default, 'do not change the default when choosing a folder for one download')
    press(dialog, 'Download')
    assert(#started == 1 and started[1] == chosen .. '/book.epub', 'confirmed download must use the chosen directory')
    assert(saved.download_dir == default, 'starting a transfer must not remember the destination')
    assert(on_saved, 'a successful transfer must be able to remember its folder')()
    assert(saved.download_dir == chosen, 'the successfully saved folder must be persisted')

    package.loaded.main = nil -- start a fresh KOReader session with saved settings
    local fresh = require('main')
    fresh.ui = gdrive.ui
    fresh:init()
    fresh:download(file)
    assert(shown.title:find(chosen, 1, true), 'the next download must use the last saved folder after restart')
    press(shown, 'Cancel')
    assert(#started == 1, 'cancelling the dialog must not start a download')

    vim.fn.writefile({ 'existing file' }, chosen .. '/book.epub')
    fresh:download(file)
    press(shown, 'Download')
    assert(#started == 1 and shown.ok_callback, 'overwriting must require confirmation')
    shown.ok_callback()
    assert(#started == 2 and started[2] == chosen .. '/book.epub', 'the user can confirm replacement in the remembered folder')

    fresh:download(file)
    dialog = shown
    press(dialog, 'Choose folder')
    picker = shown
    picker.path = default -- simulate navigating to a different parent in the picker
    local rows = picker:genItemTableFromPath(picker.path)
    assert(rows[1].text == 'Edit path', 'the native folder picker must expose path editing')
    picker:onMenuSelect(rows[1])
    local input = shown
    assert(input.input == default, 'editing must start at the folder currently shown in the picker')
    input.input = 'relative/folder'
    press(input, 'Use folder')
    assert(not shown.ok_callback and #started == 2, 'reject a non-absolute path without creating anything')
    local new = default .. '/New Series/Volume 1'
    input.input = new .. '/'
    press(input, 'Use folder')
    assert(shown.ok_callback and not vim.uv.fs_stat(new), 'creating missing directories must require confirmation')
    shown.ok_callback()
    assert(vim.uv.fs_stat(new).type == 'directory' and dialog.title:find(new, 1, true))
    assert(saved.download_dir == chosen and #started == 2, 'path creation alone must not download or change the preference')
    press(dialog, 'Download')
    assert(started[3] == new .. '/book.epub', 'download must use the newly created normalized path')
    assert(saved.download_dir == chosen, 'an unfinished transfer must not replace the remembered folder')

    fresh:download(file)
    dialog = shown
    press(dialog, 'Edit path')
    input = shown
    assert(input.input == chosen, 'the editor on the download dialog must start at the selected folder')
    input.input = chosen .. '/book.epub'
    press(input, 'Use folder')
    assert(not shown.ok_callback and #started == 3, 'an existing file is never accepted as a folder')
    input.input = chosen .. '/cancelled'
    press(input, 'Use folder')
    assert(shown.ok_callback and not vim.uv.fs_stat(input.input))
    if shown.cancel_callback then shown.cancel_callback() end
    assert(not vim.uv.fs_stat(input.input) and saved.download_dir == chosen, 'declining creation must not touch disk or preferences')
end

local ok, err = pcall(run)
vim.fn.delete(dir, 'rf')
assert(ok, err)
print('PASS: persisted destination, native folder picker, path editing and creation, cancel, and overwrite confirmation')
