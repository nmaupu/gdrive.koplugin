-- Run from the plugin root: nvim --headless --clean -l tests/profile_actions.lua
package.path = './?.lua;' .. package.path
local dir = vim.fn.tempname()
local root = dir .. '/gdrive'
local function put(path, content)
    vim.fn.mkdir(vim.fs.dirname(path), 'p')
    assert(vim.fn.writefile({ content }, path) == 0)
end
local function credentials(account, token)
    local path = root .. '/accounts/' .. account
    put(path .. '/client_id.json', '{"web":{"client_id":"' .. account .. '","client_secret":"secret"}}')
    put(path .. '/refresh_token.txt', token)
end
local config = [[{"profiles":{"Personal":{},"Shared":{"folder_id":"shared"},"Archive":{"folder_id":"archive","sync_in_profile_folder":true},"Work":{"account":"work","folder_id":"work_shelf"},"Missing":{"account":"missing"}}}]]
local queue, listing, sync_queries, merge_paths, downloads, refreshes = {}, {}, {}, {}, {}, {}
local shown, saved
local widget = { new = function(_, params) return params end }
local book = { id = 'book', name = 'book.cbz' }
local network = {
    refreshToken = function(id, _, token)
        table.insert(refreshes, { id, token })
        return { access_token = token, expires_in = 3600 }
    end,
    listFiles = function(token, folder)
        table.insert(listing, { token, folder })
        return { files = { book } }
    end,
    findFile = function(token, name, parent, mime)
        if name == 'KOReader_Sync' then
            assert(parent and mime == 'application/vnd.google-apps.folder')
            table.insert(sync_queries, { token, parent })
            return { id = token .. '-' .. parent .. '-sync' }
        end
        if name == 'annotations' then return { id = parent .. '-ann' } end
    end,
    uploadFile = function() return true end,
    getAccountEmail = function(token) return token .. '@example.test' end,
}
local deps = {
    gettext = function(s) return s end,
    json = vim.json,
    logger = {},
    network = network,
    annotations = {
        write_annotations_json = function(_, _, sdr_dir, name)
            local path = sdr_dir .. '/' .. name
            put(path, '{}')
            return path
        end,
        sync_callback = function(_, _, cache) table.insert(merge_paths, cache); return true end,
    },
    progress = { push = function() return true end, get_current_progress = function() end },
    util = { partialMD5 = function() return 'hash' end },
    datastorage = { getFullDataDir = function() return dir end, getDataDir = function() return dir end },
    ['frontend/docsettings'] = { getSidecarDir = function() return dir .. '/sdr' end },
    ['libs/libkoreader-lfs'] = {
        attributes = function(p, key)
            local attr = vim.uv.fs_stat(p)
            return key == 'mode' and attr and attr.type or attr
        end,
        mkdir = function(p) return vim.uv.fs_mkdir(p, 448) end,
    },
    ['ui/widget/container/widgetcontainer'] = { extend = function(_, class) return class end },
    ['ui/widget/infomessage'] = widget,
    ['ui/widget/confirmbox'] = widget,
    ['ui/widget/menu'] = widget,
    ['ui/widget/buttondialog'] = widget,
    ['ui/widget/pathchooser'] = widget,
    ['ui/uimanager'] = {
        show = function(_, w) shown = w end,
        close = function() end,
        scheduleIn = function(_, _, cb) table.insert(queue, cb) end,
    },
    ['ui/trapper'] = {
        wrap = function(_, cb) cb() end,
        dismissableRunInSubprocess = function(_, cb) return true, cb() end,
    },
    ['ffi/util'] = { template = function(s, ...)
        local values = { ... }
        return (s:gsub('%%(%d)', function(i) return tostring(values[tonumber(i)]) end))
    end },
    download = { start = function(_, _, auth) table.insert(downloads, auth.refresh_token) end },
}
for name, mod in pairs(deps) do package.loaded[name] = mod end
_G.G_reader_settings = {
    readSetting = function() return saved end,
    saveSetting = function(_, _, new) saved = new end,
}

local function find(items, name)
    for _, item in ipairs(items or {}) do
        if item.text == name then return item end
    end
    error('Missing menu item: ' .. name)
end
local function flush()
    while #queue > 0 do table.remove(queue, 1)() end
end

local ok, err = pcall(function()
    credentials('default', 'default-token')
    credentials('work', 'work-token')
    put(root .. '/config.json', config)
    saved = { access_token = 'old-persisted-token', refresh_token = 'old-refresh', auto_sync = true, download_dir = dir }
    local gdrive = require('main')
    gdrive.ui = { document = { file = 'book.cbz' }, menu = { registerToMainMenu = function() end } }
    gdrive:init()
    local menu = {}
    gdrive:addToMainMenu(menu)
    local items = menu.gdrive.sub_item_table
    local settings = find(items, 'Settings').sub_item_table
    local function choose(name)
        find(items, 'Active profile').callback()
        find(shown.item_table, name).callback()
    end
    local function browse()
        find(items, 'Browse').callback()
        flush()
    end

    find(settings, 'Reload configuration').callback()
    assert(shown.text == 'Configuration loaded. Choose an active profile.', 'valid config should report what to do next')
    browse()
    assert(#listing == 0, 'multiple profiles require an initial selection')
    choose('Shared')
    assert(saved.active_profile == 'Shared' and not saved.access_token and not saved.refresh_token)
    browse()
    assert(vim.deep_equal(listing[1], { 'default-token', 'shared' }))
    find(shown.item_table, 'book.cbz').callback()
    local stale_dialog = shown
    find(stale_dialog.buttons[2], 'Download').callback()
    assert(downloads[1] == 'default-token')
    gdrive:sync(true)
    assert(vim.deep_equal(sync_queries[1], { 'default-token', 'root' }))
    assert(merge_paths[1]:find('.default.default-token-root-sync-ann.sync', 1, true))

    gdrive:onReaderReady() -- captures the Shared profile
    choose('Work')
    find(stale_dialog.buttons[2], 'Download').callback()
    flush()
    assert(#downloads == 1 and #merge_paths == 1, 'stale operations must not retarget to Work')
    browse()
    assert(vim.deep_equal(listing[2], { 'work-token', 'work_shelf' }))
    local other_ui = setmetatable({ ui = { menu = { registerToMainMenu = function() end } } }, { __index = gdrive })
    other_ui:init()
    assert(other_ui:getContext(true).auth.access_token == 'work-token', 'reader and file manager must share current auth')
    find(shown.item_table, 'book.cbz').callback()
    find(shown.buttons[2], 'Download').callback()
    assert(downloads[2] == 'work-token', 'download must inherit Browse account')
    gdrive:sync(true)
    assert(vim.deep_equal(sync_queries[2], { 'work-token', 'root' }))
    assert(merge_paths[2]:find('.work.work-token-root-sync-ann.sync', 1, true))
    find(settings, 'Test connection').callback()
    assert(shown.text:find('work-token@example.test', 1, true))

    choose('Personal')
    assert(other_ui:getContext(true).profile.account == 'default', 'changing profiles must affect all plugin instances')
    gdrive:sync(true)
    assert(#sync_queries == 2 and merge_paths[3] == merge_paths[1], 'same account root profiles should share a sync destination')
    choose('Archive')
    gdrive:sync(true)
    assert(vim.deep_equal(sync_queries[3], { 'default-token', 'archive' }))
    assert(merge_paths[4] ~= merge_paths[1], 'opt-in destination must have a separate cache')

    choose('Missing')
    browse()
    assert(#listing == 2 and shown.text:find('/accounts/missing/client_id.json', 1, true), 'no fallback on missing credentials')

    choose('Work')
    credentials('work', 'rotated-token')
    find(settings, 'Reload configuration').callback()
    browse()
    assert(vim.deep_equal(listing[3], { 'rotated-token', 'work_shelf' }), 'reload must invalidate cached auth')
    put(root .. '/config.json', '{"profiles":{"Shared":{"folder_id":"shared"}}}')
    find(settings, 'Reload configuration').callback()
    browse()
    assert(#listing == 3 and shown.text:find('profile', 1, true), 'removed profiles must pause browsing')
    put(root .. '/config.json', '{')
    find(settings, 'Reload configuration').callback()
    gdrive:sync(true)
    assert(#merge_paths == 4 and shown.text:find('config.json', 1, true), 'invalid config must prevent sync')

    saved = {}
    package.loaded.main = nil -- start a fresh KOReader session with no saved profile
    put(root .. '/config.json', '{"profiles":{"Bayetto":{"folder_id":"shared"}}}')
    local fresh = require('main')
    fresh.ui = gdrive.ui
    fresh:init()
    assert(saved.active_profile == 'Bayetto', 'the only profile should be selected and remembered automatically')
    fresh:openBrowse()
    flush()
    assert(vim.deep_equal(listing[4], { 'default-token', 'shared' }), 'the only profile must work without choosing it manually')
    assert(os.remove(root .. '/config.json'))
    fresh:reloadConfiguration(true)
    fresh:openBrowse()
    flush()
    assert(#listing == 4, 'removing an auto-selected profile must not silently switch to My Drive')
end)
vim.fn.delete(dir, 'rf')
assert(ok, err)
print('PASS: account switching, reload, routing, isolated caches, and stale-action protection')
