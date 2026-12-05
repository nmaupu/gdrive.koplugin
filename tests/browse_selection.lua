-- Run from the plugin root: nvim --headless --clean -l tests/browse_selection.lua
package.path = './?.lua;' .. package.path
local root = vim.fn.tempname()
assert(vim.uv.fs_mkdir(root, 448))
local folder = { id = 'sub', name = 'Subfolder', mimeType = 'application/vnd.google-apps.folder' }
local one, two, three = { id = 'one', name = 'Chapter 1.cbz' }, { id = 'two', name = 'Chapter 2.cbz' },
    { id = 'three', name = 'Chapter 10.cbz' }
local context = { auth = { access_token = 'cached' } }
local current, in_worker, shown, started, started_dir, single, requests = true, false, nil, nil, nil, nil, 0
local complete_batch
local visible = {}
local widget = { new = function(_, params) return params end }
local deps = {
    gettext = function(s) return s end,
    json = vim.json,
    network = { listFiles = function(token, parent)
        assert(in_worker and token == 'cached', 'Drive pages must be fetched in a worker')
        requests = requests + 1
        return { files = parent == 'sub' and { three } or { folder, one, two } }
    end },
    datastorage = {}, util = {}, annotations = {}, progress = {}, gdrive_sync = {},
    ['frontend/docsettings'] = {},
    ['libs/libkoreader-lfs'] = { attributes = function(path, key)
        local attr = vim.uv.fs_stat(path)
        return key == 'mode' and attr and attr.type or attr
    end },
    ['ffi/util'] = { template = function(s, ...)
        local args = { ... }
        return (s:gsub('%%(%d)', function(i) return tostring(args[tonumber(i)]) end))
    end },
    ['ui/widget/container/widgetcontainer'] = { extend = function(_, class) return class end },
    ['ui/widget/confirmbox'] = widget, ['ui/widget/infomessage'] = widget,
    ['ui/widget/buttondialog'] = widget,
    ['ui/widget/menu'] = { new = function(_, params)
        params.switchItemTable = function(self, title, items, itemnumber)
            self.title, self.item_table, self.updated_at = title, items, itemnumber
        end
        return params
    end },
    ['ui/uimanager'] = {
        show = function(_, value) shown, visible[value] = value, true end,
        close = function(_, value) visible[value] = nil end,
        isWidgetShown = function(_, value) return visible[value] end,
    },
    ['ui/trapper'] = {
        wrap = function(_, run) run() end,
        dismissableRunInSubprocess = function(_, run)
            in_worker = true
            local value = run()
            in_worker = false
            return true, value
        end,
    },
    download = {
        start = function(file, path) single = { file.id, path } end,
        startBatch = function(files, path, auth, _, _, on_complete)
            assert(auth == context.auth and not in_worker)
            started, started_dir = files, path
            complete_batch = function()
                if on_complete then on_complete() end
            end
        end,
    },
}
for name, dep in pairs(deps) do package.loaded[name] = dep end

local function press(rows, label)
    for _, row in ipairs(rows) do
        if row.text == label then return row.callback() end
    end
    error('Missing selection action: ' .. label)
end

local function run()
    local gdrive = require('main')
    gdrive.settings = { download_dir = root }
    gdrive.getAccessToken = function(_, ctx, _, cb) cb(ctx.auth.access_token) end
    gdrive.isCurrentContext = function(_, ctx) return current and ctx == context end
    gdrive:browse(context, nil, 'Drive')
    local listing = shown
    press(listing.item_table, 'Chapter 1.cbz')
    press(shown.buttons[2], 'Download')
    assert(vim.deep_equal(single, { 'one', root .. '/Chapter 1.cbz' }), 'normal taps must still download a single file')

    press(listing.item_table, 'Select files')
    press(listing.item_table, '[ ] Chapter 2.cbz')
    assert(listing.updated_at == -1, 'toggling a file must preserve the browsing page')
    press(listing.item_table, 'Download selected (1)')
    press(shown.buttons[2], 'Download')
    assert(#started == 1 and started[1] == two and started_dir == root, 'only selected files may download')
    assert(requests == 1, 'selection must not refetch the folder')
    complete_batch()
    press(listing.item_table, 'Select files')

    press(listing.item_table, 'Select all')
    press(listing.item_table, 'Download selected (2)')
    press(shown.buttons[2], 'Download')
    assert(vim.deep_equal(started, { one, two }), 'select all must preserve order and exclude subfolders')
    assert(listing.title == 'Drive (2 selected)', 'keep the selection while the batch is running')
    complete_batch()
    assert(listing.title == 'Drive' and requests == 1, 'batch completion must restore browsing without reloading Drive')
    press(listing.item_table, 'Select files')
    assert(listing.title == 'Drive (0 selected)', 'a new selection must not include files from the completed batch')
    press(listing.item_table, 'Select all')
    press(listing.item_table, 'Download selected (2)')
    press(shown.buttons[2], 'Cancel')
    assert(listing.title == 'Drive (2 selected)', 'cancelling the destination dialog must keep the selection')
    press(listing.item_table, 'Download selected (2)')
    press(shown.buttons[2], 'Download')
    deps['ui/uimanager']:close(listing)
    complete_batch()
    assert(listing.title == 'Drive (2 selected)', 'batch completion must not redraw a closed menu')

    gdrive:browse(context, nil, 'Drive')
    press(shown.item_table, '[DIR] Subfolder')
    local nested = shown
    press(nested.item_table, 'Select files')
    press(nested.item_table, 'Select all')
    press(nested.item_table, 'Download selected (1)')
    local stale_dialog = shown
    started, current = nil, false
    press(stale_dialog.buttons[2], 'Download')
    assert(not started, 'a stale folder selection must not start a batch after switching profiles')
end
local ok, err = pcall(run)
vim.fn.delete(root, 'rf')
assert(ok, err)
print('PASS: folder-local multi-select, return to browsing on batch success, and safe destination confirmation')
