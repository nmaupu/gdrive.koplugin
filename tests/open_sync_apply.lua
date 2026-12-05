-- Run from the plugin root: nvim --headless --clean -l tests/open_sync_apply.lua
package.path = './?.lua;' .. package.path
local root = vim.fn.tempname()
local credentials = root .. '/gdrive/accounts/default'
local settings, sidecar, staging = root .. '/settings', root .. '/book.sdr', root .. '/stage'
for _, path in ipairs({ credentials, settings, sidecar, staging }) do vim.fn.mkdir(path, 'p') end
local function put(path, bytes)
    local f = assert(io.open(path, 'wb'))
    assert(f:write(bytes))
    assert(f:close())
end
local function get(path)
    local f = io.open(path, 'rb')
    if not f then return end
    local bytes = f:read('*a')
    assert(f:close())
    return bytes
end
put(credentials .. '/client_id.json', '{"installed":{"client_id":"client","client_secret":"secret"}}')
put(credentials .. '/refresh_token.txt', 'refresh')
local function attributes(path, key)
    local st = vim.uv.fs_stat(path)
    if not st then return end
    local attr = { mode = st.type, size = st.size, ino = st.ino, dev = st.dev,
        modification = st.mtime.sec, change = st.ctime.sec }
    if key then return attr[key] end
    return attr
end
local scheduled, options, cancelled, writing, page, jumps, actions = {}, nil, 0, false, 1, {}, {}
local deps = {
    gettext = function(s) return s end,
    json = vim.json,
    logger = { dbg = function() end, warn = function() end },
    datastorage = { getFullDataDir = function() return root end, getDataDir = function() return root end },
    ['libs/libkoreader-lfs'] = { attributes = attributes, mkdir = function(p) return vim.uv.fs_mkdir(p, 448) end },
    ['frontend/docsettings'] = { getSidecarDir = function() return sidecar end, open = function() end },
    ['ui/widget/container/widgetcontainer'] = { extend = function(_, class) return class end },
    ['ui/uimanager'] = {
        scheduleIn = function(_, _, callback) table.insert(scheduled, callback) end,
        broadcastEvent = function() end,
    },
    ['ui/event'] = { new = function(_, name, value) return { name = name, value = value } end },
    ['ui/widget/infomessage'] = {}, ['ui/widget/confirmbox'] = {}, ['ui/widget/menu'] = {},
    util = { partialMD5 = function() return 'hash' end },
    network = {
        findFile = function(_, name) table.insert(actions, name); return { id = 'drive-folder' } end,
        updateFile = function() table.insert(actions, 'update'); return true end,
    },
    open_sync = {
        start = function(value) options = value end,
        cancel = function() cancelled = cancelled + 1 end,
        isWriting = function(account, parent)
            assert(account == 'default' and parent == 'root')
            return writing
        end,
    },
}
for name, dep in pairs(deps) do package.loaded[name] = dep end
local saved = { auto_sync = true }
_G.G_reader_settings = {
    readSetting = function() return saved end,
    saveSetting = function(_, _, value) saved = value end,
}
local gdrive = require('main')
local doc = { file = 'book.pdf', info = { has_pages = true }, is_pdf = true }
local function annotation(p) return { page = p, datetime = '2026-12-04 12:00:00' } end
local function reset_annotations()
    gdrive.ui.annotation.annotations = { annotation(1) }
end

gdrive.ui = {
    document = doc, menu = { registerToMainMenu = function() end },
    annotation = { onSaveSettings = function() end },
    paging = { getLastProgress = function() return page end, getLastPercent = function() return 0.1 end },
    handleEvent = function(_, event) table.insert(jumps, event.value) end,
}
gdrive:init()
local paths = {
    annotation_in = staging .. '/annotations.in', annotation_out = staging .. '/annotations.out',
    progress_in = staging .. '/progress.in',
    vocabulary_in = staging .. '/vocabulary.in', vocabulary_out = staging .. '/vocabulary.out',
}
local vocab = settings .. '/vocabulary_builder.sqlite3'
local function db(label) return 'SQLite format 3\0' .. string.rep('x', 100) .. label end
local cache = sidecar .. '/hash.json.default.ann.sync'
local function start()
    options = nil
    gdrive:onReaderReady()
    assert(table.remove(scheduled, 1), 'book-open sync should be delayed')()
    assert(options, 'book-open sync should submit to the background job manager')
    return options
end
local function run()
    put(vocab, db('initial'))
    put(paths.vocabulary_in, db('remote'))
    put(paths.annotation_in, vim.json.encode({ ['BOOKMARK|3'] = annotation(3) }))
    put(paths.progress_in, '{"progress":7,"percentage":0.7}')
    put(cache, '{}')
    reset_annotations()
    assert(gdrive.startOpenSync, 'missing background book-open integration')
    local job = start()
    assert(job.is_current() and job.parent == 'root' and job.account == 'default')
    assert(job.auth.client_id == 'client' and job.annotation_name == 'hash.json')
    page = 2
    table.insert(gdrive.ui.annotation.annotations, annotation(2))
    put(vocab .. '-wal', 'unsaved vocabulary')
    local choice = job.apply({ sync_folder = 'sync', annotations = { id = 'remote', folder = 'ann' },
        progress = true, vocabulary = { action = 'download' } }, paths)
    assert(choice.annotations and not choice.vocabulary and #jumps == 0)
    assert(get(vocab) == db('initial'), 'a newly active WAL must prevent DB replacement')
    local snapshot = get(paths.annotation_out)
    local bookmarks = vim.json.decode(snapshot)
    assert(bookmarks['BOOKMARK|1'] and bookmarks['BOOKMARK|2'] and bookmarks['BOOKMARK|3'],
        'the merge must use live annotations after the fetch')
    assert(get(cache) == '{}', 'the snapshot must not advance before upload')
    job.committed({ annotations = false, annotation_folder = 'ann' }, paths)
    assert(get(cache) == '{}', 'failed upload must leave the baseline untouched')
    table.insert(gdrive.ui.annotation.annotations, annotation(4))
    job.committed({ annotations = true, annotation_folder = 'ann' }, paths)
    assert(get(cache) == snapshot, 'successful upload must publish the sent bytes, not later edits')

    os.remove(vocab .. '-wal')
    put(vocab .. '-journal', '') -- SQLite TRUNCATE mode leaves an empty journal when idle.
    reset_annotations()
    job = start()
    assert(job.cached_folder == 'sync', 'the private session may reuse its learned folder')
    job.apply({ progress = true, vocabulary = { action = 'download' } }, paths)
    assert(jumps[1] == 7 and get(vocab) == db('remote'), 'unchanged position and vocabulary may be updated')
    job = start()
    if gdrive.onPageUpdate then
        gdrive:onPageUpdate(3)
        gdrive:onPageUpdate(page)
    end
    job.apply({ progress = true }, paths)
    assert(#jumps == 1, 'turning forward and back still invalidates a late progress jump')
    put(paths.vocabulary_in, 'corrupt')
    job.apply({ vocabulary = { action = 'download' } }, paths)
    assert(get(vocab) == db('remote'), 'invalid SQLite must not replace the live database')

    job = start()
    put(vocab, db('local file changed during fetch'))
    choice = job.apply({ vocabulary = { action = 'upload' } }, paths)
    assert(not choice.vocabulary, 'a vocabulary change invalidates the upload choice')
    job = start()
    choice = job.apply({ vocabulary = { action = 'upload' } }, paths)
    assert(choice.vocabulary and get(paths.vocabulary_out) == get(vocab), 'upload must use a staged snapshot')

    put(paths.annotation_in, 'truncated')
    choice = job.apply({ annotations = { id = 'remote', folder = 'ann' } }, paths)
    assert(not choice.annotations, 'invalid downloaded annotations must not be overwritten on Drive')

    local before = cancelled
    gdrive:onCloseDocument()
    assert(cancelled > before and not job.is_current(), 'close must invalidate even before the UI releases its document')
    job = start()
    gdrive:reloadConfiguration(false)
    assert(not job.is_current(), 'reload must invalidate a job, even with the same profile')

    writing = true
    reset_annotations()
    job = start()
    job.auth.access_token, job.auth.token_expiry = 'access', os.time() + 3600
    gdrive:sync(false)
    gdrive:smartSyncVocabulary(false)
    assert(#actions == 0, 'manual and close writes must not overlap a background write')
    writing = false
end

local ok, err = pcall(run)
vim.fn.delete(root, 'rf')
assert(ok, err)
print('PASS: stale-result guards, live merge, exact snapshots, late progress, vocabulary safety, and write conflicts')
