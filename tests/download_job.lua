-- Run from the plugin root: nvim --headless --clean -l tests/download_job.lua
package.path = './?.lua;' .. package.path
local dir = vim.fn.tempname()
assert(vim.uv.fs_mkdir(dir, 448))
local dest = dir .. '/book.epub'
local file = { id = 'book', name = 'book.epub', size = '8' }
local auth = {
    client_id = 'client', client_secret = 'secret', refresh_token = 'refresh',
    access_token = 'cached', token_expiry = os.time() + 3600,
}
local function put(path, body, mode)
    local f = assert(io.open(path, mode or 'wb'))
    assert(f:write(body))
    assert(f:close())
end
local function get(path)
    local f = assert(io.open(path, 'rb'))
    local body = f:read('*a')
    assert(f:close())
    return body
end

local job, queue, shown, fail_spawn, spawn_attempts, in_worker, dirty, legacy_dialog
local widget = { new = function(_, params) return params end }
local network = {}
local deps = {
    gettext = function(s) return s end,
    logger = { warn = function() end },
    device = { screen = { scaleBySize = function(_, size) return size end } },
    network = network,
    ['ui/font'] = { getFace = function() return {} end },
    ['ui/widget/infomessage'] = widget,
    ['ui/widget/buttondialog'] = { new = function(_, params)
        if not legacy_dialog then
            params.addWidget = function(self, child) self.progress = child end
            params.getAddedWidgetAvailableWidth = function() return 100 end
        end
        params.setTitle = function(self, title) self.title = title end
        params.onCloseWidget = function() end
        return params
    end },
    ['ui/widget/progresswidget'] = { new = function(_, params)
        params.setPercentage = function(self, value) self.percentage = value end
        return params
    end },
    ['ui/widget/textwidget'] = { new = function(_, params)
        params.setText = function(self, value) self.text = value end
        return params
    end },
    ['ui/uimanager'] = {
        show = function(_, w) shown = w end,
        close = function(_, w)
            if shown == w then shown = nil end
            w:onCloseWidget()
        end,
        scheduleIn = function(_, _, cb) table.insert(queue, cb) end,
        setDirty = function() dirty = true end,
    },
    ['libs/libkoreader-lfs'] = {
        mkdir = function(p) return vim.uv.fs_mkdir(p, 448) end,
        rmdir = vim.uv.fs_rmdir,
        attributes = function(p, key)
            local attr = vim.uv.fs_stat(p)
            if not key then return attr end
            return attr and attr[key]
        end,
    },
    ['ffi/util'] = {
        template = function(s, ...)
            local args = { ... }
            return (s:gsub('%%(%d)', function(i) return tostring(args[tonumber(i)]) end))
        end,
        runInSubProcess = function(func)
            spawn_attempts = spawn_attempts + 1
            if fail_spawn then return false end
            job = { task = coroutine.create(func), done = false }
            return 42
        end,
        isSubProcessDone = function(pid)
            assert(pid == 42)
            return job.done
        end,
        terminateSubProcess = function(pid)
            assert(pid == 42)
            job.done = true
        end,
    },
}
for name, dep in pairs(deps) do package.loaded[name] = dep end

local function tick()
    assert(table.remove(queue, 1), 'no UI poll scheduled')()
end
local function run_worker()
    assert(job, 'no child process was started')
    in_worker = true
    local ok, err = coroutine.resume(job.task)
    in_worker = false
    assert(ok, err)
    job.done = coroutine.status(job.task) == 'dead'
end
local function reset()
    assert(not queue or #queue == 0, 'a completed download must not leave a poll scheduled')
    job, queue, shown, fail_spawn, spawn_attempts, dirty = nil, {}, nil, false, 0, false
    network.downloadFileStream = function(token, id, path)
        assert(in_worker and id == 'book')
        assert(token == 'cached' or token == 'fresh')
        put(path, '1234')
        coroutine.yield()
        put(path, '5678', 'ab')
        return true
    end
    assert(vim.deep_equal(vim.fn.readdir(dir), { 'book.epub' }), 'previous run left staging data behind')
    put(dest, 'previous')
end

local function run()
    local download = require('download')
    put(dest, 'previous')
    reset()
    local saved_count = 0
    local function on_saved()
        assert(not in_worker and get(dest) == '12345678', 'only report success once the full file is published')
        saved_count = saved_count + 1
    end
    download.start(file, dest, auth, on_saved)
    assert(job and coroutine.status(job.task) == 'suspended' and get(dest) == 'previous', 'start must not run the transfer inline')
    local dialog = assert(shown)
    run_worker()
    tick()
    assert(dirty and dialog.progress.percentage == 0.5, 'half of a known-size file must show 50%')
    assert(get(dest) == 'previous' and saved_count == 0, 'partial download must not replace or remember the destination')
    run_worker()
    tick()
    assert(get(dest) == '12345678' and saved_count == 1, 'completed download must publish and report success exactly once')

    reset()
    local expired = vim.deepcopy(auth)
    expired.token_expiry = 1
    network.refreshToken = function(id, secret, token)
        assert(in_worker and id == 'client' and secret == 'secret' and token == 'refresh')
        return { access_token = 'fresh' }
    end
    local stream = network.downloadFileStream
    network.downloadFileStream = function(token, ...)
        assert(token == 'fresh', 'worker must use the refreshed token')
        return stream(token, ...)
    end
    local function unexpected_save() saved_count = saved_count + 1 end
    download.start({ id = 'book', name = 'book.epub' }, dest, expired, unexpected_save)
    dialog = assert(shown)
    run_worker()
    tick()
    assert(dialog.progress.text:find('4', 1, true) and not dialog.progress.text:find('%%'),
        'unknown-size files must show a byte count without guessing a percentage')
    dialog.buttons[1][1].callback()
    tick()
    tick()
    assert(job.done and get(dest) == 'previous' and saved_count == 1, 'cancelling must not publish or remember anything')

    reset()
    download.start(file, dest, auth)
    dialog = assert(shown)
    run_worker()
    run_worker()
    dialog.buttons[1][1].callback()
    tick()
    assert(get(dest) == 'previous', 'a cancelled completed worker must not publish before UI finalization')

    reset()
    download.start(file, dest, auth)
    dialog = assert(shown)
    run_worker()
    deps['ui/uimanager']:close(dialog)
    tick()
    tick()
    assert(job.done and get(dest) == 'previous', 'closing the progress dialog must clean up the child')

    reset()
    network.downloadFileStream = function(_, _, path)
        put(path, 'partial')
        return false
    end
    download.start(file, dest, auth, unexpected_save)
    run_worker()
    tick()
    assert(get(dest) == 'previous' and shown.text:find('failed') and saved_count == 1,
        'worker failure must not publish or remember the destination')

    reset()
    fail_spawn = true
    download.start(file, dest, auth)
    assert(not job and get(dest) == 'previous' and shown.text:find('failed'), 'spawn failure must preserve the destination')

    reset()
    download.start(file, dir .. '/missing/book.epub', auth)
    assert(spawn_attempts == 0 and shown.text:find('failed'), 'an unavailable directory must fail before spawning')

    reset()
    legacy_dialog = true
    download.start(file, dest, auth)
    dialog = assert(shown)
    run_worker()
    tick()
    assert(dialog.title:find('50%', 1, true), 'older KOReader versions must show percentage as text')
    run_worker()
    tick()
    legacy_dialog = false

    reset()
    local rename = os.rename
    os.rename = function() return nil, 'simulated rename failure' end
    download.start(file, dest, auth, unexpected_save)
    local ok, err = pcall(function()
        run_worker()
        run_worker()
        tick()
    end)
    os.rename = rename
    assert(ok, err)
    assert(get(dest) == 'previous' and shown.text:find('failed') and saved_count == 1,
        'rename failure must preserve the destination and not report success')
    reset()

    local batch_dir = dir .. '/batch'
    assert(vim.uv.fs_mkdir(batch_dir, 448))
    put(batch_dir .. '/Existing.cbz', 'existing')
    local attempted, successes, completions = {}, 0, 0
    local function on_complete() completions = completions + 1 end
    network.downloadFileStream = function(token, id, path)
        assert(in_worker and token == 'cached')
        attempted[#attempted + 1] = id
        put(path, '1234')
        if id == 'failure' then return false end
        coroutine.yield()
        put(path, '5678', 'ab')
        return true
    end
    assert(download.startBatch, 'a batch must use one sequential background queue')
    download.startBatch({
        { id = 'existing', name = 'Existing.cbz', size = '8' },
        { id = 'first', name = 'Chapter/One.cbz', size = '8' },
        { id = 'collision', name = 'Chapter_One.cbz', size = '8' },
        { id = 'failure', name = 'Failed.cbz', size = '8' },
        { id = 'unknown', name = 'Unknown.cbz' },
    }, batch_dir, auth, function() successes = successes + 1 end, nil, on_complete)
    dialog = assert(shown)
    assert(dialog.title:find('2 of 5', 1, true) and dialog.progress.percentage == 0)
    run_worker()
    tick()
    assert(dialog.progress.percentage == 0.5 and successes == 0, 'batch progress bar must measure the current file')
    run_worker()
    tick()
    assert(shown.title:find('4 of 5', 1, true) and shown.progress.percentage == 0,
        'after skipping the name collision, the next file starts at zero')
    run_worker()
    tick()
    assert(shown.title:find('5 of 5', 1, true) and shown.progress.text:find('0'),
        'continue after failure and use bytes for a file with unknown size')
    run_worker()
    tick()
    assert(shown.progress.text:find('4'))
    run_worker()
    tick()
    assert(shown.text:find('Saved: 2') and shown.text:find('Skipped: 2') and shown.text:find('Failed: 1'))
    assert(successes == 2 and #queue == 0 and table.concat(attempted, ',') == 'first,failure,unknown')
    assert(completions == 0, 'a failed batch must not signal successful completion')
    assert(get(batch_dir .. '/Existing.cbz') == 'existing', 'existing destination must be left intact')
    assert(vim.deep_equal(vim.fn.readdir(batch_dir), { 'Chapter_One.cbz', 'Existing.cbz', 'Unknown.cbz' }),
        'only complete files should be visible after a batch')

    attempted, successes = {}, 0
    download.startBatch({
        { id = 'complete', name = 'Complete.cbz', size = 8 },
        { id = 'cancelled', name = 'Cancelled.cbz', size = 8 },
        { id = 'never', name = 'Never.cbz', size = 8 },
    }, batch_dir, auth, function() successes = successes + 1 end, nil, on_complete)
    run_worker()
    run_worker()
    tick()
    dialog = assert(shown)
    run_worker()
    dialog.buttons[1][1].callback()
    tick()
    tick()
    assert(successes == 1 and #queue == 0 and table.concat(attempted, ',') == 'complete,cancelled')
    assert(get(batch_dir .. '/Complete.cbz') == '12345678' and not vim.uv.fs_stat(batch_dir .. '/Cancelled.cbz'))
    assert(shown.text:find('cancelled') and shown.text:find('Saved: 1'), 'cancel stops the queue but keeps completed files')
    assert(completions == 0, 'a cancelled batch must not signal successful completion')

    download.startBatch({ { id = 'race', name = 'Late.cbz', size = 8 } }, batch_dir, auth, nil, nil, on_complete)
    run_worker()
    put(batch_dir .. '/Late.cbz', 'appeared mid-transfer')
    run_worker()
    tick()
    assert(get(batch_dir .. '/Late.cbz') == 'appeared mid-transfer' and shown.text:find('Skipped: 1'))
    assert(completions == 1, 'a batch with no remaining files must signal successful completion exactly once')

    download.startBatch({
        { id = 'existing', name = 'Existing.cbz', size = 8 },
        { id = 'save', name = 'Saved.cbz', size = 8 },
    }, batch_dir, auth, nil, nil, function()
        assert(get(batch_dir .. '/Saved.cbz') == '12345678', 'batch completion must run after publication')
        on_complete()
    end)
    run_worker()
    tick()
    assert(completions == 1, 'a partial transfer is not a completed batch')
    run_worker()
    tick()
    assert(completions == 2, 'saving the last file must signal successful completion')

    download.startBatch({ { id = 'existing', name = 'Existing.cbz', size = 8 } }, batch_dir, auth, nil, nil, on_complete)
    assert(completions == 3 and #queue == 0 and shown.text:find('Skipped: 1'),
        'an all-skipped batch must complete without scheduling a worker')
end

local ok, err = pcall(run)
vim.fn.delete(dir, 'rf')
assert(ok, err)
print('PASS: single and batch progress, cancellation, skip handling, token refresh, and safe publication')
