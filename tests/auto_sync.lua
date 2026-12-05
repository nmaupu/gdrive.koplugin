-- Run from the plugin root: nvim --headless --clean -l tests/auto_sync.lua
package.path = './?.lua;' .. package.path
local scheduled, calls = {}, {}
local dir = vim.fn.tempname()
local credentials = dir .. '/gdrive/accounts/default'
vim.fn.mkdir(credentials, 'p')
vim.fn.writefile({ '{"installed":{"client_id":"client","client_secret":"secret"}}' }, credentials .. '/client_id.json')
vim.fn.writefile({ 'token' }, credentials .. '/refresh_token.txt')
local deps = {
    gettext = function(s) return s end,
    json = vim.json,
    datastorage = { getFullDataDir = function() return dir end },
    ['libs/libkoreader-lfs'] = { attributes = vim.uv.fs_stat },
    ['ui/widget/container/widgetcontainer'] = { extend = function(_, class) return class end },
    ['ui/uimanager'] = { scheduleIn = function(_, _, callback) table.insert(scheduled, callback) end },
}
for _, name in ipairs({ 'ui/widget/infomessage', 'ui/widget/confirmbox', 'ui/widget/menu',
    'frontend/docsettings', 'util', 'annotations', 'gdrive_sync', 'progress',
}) do
    deps[name] = {}
end
for name, dep in pairs(deps) do package.loaded[name] = dep end

-- Simulate updating an authenticated installation with the old auto-sync setting.
local saved_settings = { client_id = 'client', refresh_token = 'token', auto_sync = true }
_G.G_reader_settings = {
    readSetting = function() return saved_settings end,
    saveSetting = function(_, _, value) saved_settings = value end,
}
local gdrive = require('main')
gdrive.ui = { document = { file = 'book.cbz' }, menu = { registerToMainMenu = function() end } }
local function record(action)
    return function(_, interactive)
        assert(interactive == false)
        table.insert(calls, action)
    end
end
gdrive.startOpenSync = function(_, document, context, _, is_current)
    assert(document == gdrive.ui.document and context and is_current())
    table.insert(calls, 'background')
end
gdrive.sync = record('annotations')
gdrive.pullProgress = record('pull progress')
package.loaded.progress.get_current_progress = function() return { progress = 1 } end
gdrive.pushProgress = record('push progress')
gdrive.smartSyncVocabulary = record('vocabulary')
gdrive:init()

gdrive:onCloseDocument()
assert(#calls == 0 and #scheduled == 0, 'leaving a book must not sync with legacy settings unless close sync is enabled')

gdrive:onReaderReady()
assert(#scheduled == 1, 'opening a book must still schedule auto-sync')
table.remove(scheduled, 1)()
assert(table.concat(calls, ',') == 'background', 'opening a book must not run the synchronous sync paths')

calls = {}
gdrive:onReaderReady()
gdrive:onCloseDocument()
gdrive.ui.document = nil -- ReaderUI releases the document after dispatching CloseDocument.
table.remove(scheduled, 1)()
assert(#calls == 0, 'a pending open sync must not hit Drive after the book closes')

local menu = {}
gdrive:addToMainMenu(menu)
local settings_menu
for _, row in ipairs(menu.gdrive.sub_item_table) do
    if row.text == 'Settings' then settings_menu = row.sub_item_table end
end
local close_toggle
for _, row in ipairs(assert(settings_menu)) do
    if row.text == 'Auto-sync on close' then close_toggle = row end
end
assert(close_toggle and not close_toggle.checked_func(), 'close sync must be off by default and configurable')
close_toggle.callback()
assert(close_toggle.checked_func() and saved_settings.auto_sync_on_close, 'enabling close sync must be persisted')

gdrive.settings.auto_sync = false
gdrive.ui.document = { file = 'book.cbz' }
gdrive:onCloseDocument()
assert(table.concat(calls, ',') == 'annotations,push progress,vocabulary', 'close sync must work when opted in, independently of open sync')
gdrive:onReaderReady()
assert(#scheduled == 0, 'opting in to close sync must not enable open sync')
vim.fn.delete(dir, 'rf')
print('PASS: no default close sync, background open sync, no stale open sync, and explicit close opt-in')
