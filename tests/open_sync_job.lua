-- Run from the plugin root: nvim --headless --clean -l tests/open_sync_job.lua
package.path = './?.lua;' .. package.path
local root = vim.fn.tempname()
assert(vim.uv.fs_mkdir(root, 448))
local queue, child, now, in_worker, current, fail_lookup, fail_download
local applied, committed, terminated, uploaded, fail_spawn, fail_upload, absent
local auth = { client_id = 'client', client_secret = 'secret', refresh_token = 'refresh' }
local function put(path, bytes)
    local f = assert(io.open(path, 'wb'))
    assert(f:write(bytes))
    assert(f:close())
end
local function get(path)
    local f = assert(io.open(path, 'rb'))
    local bytes = f:read('*a')
    assert(f:close())
    return bytes
end
local function worker_only(token)
    assert(in_worker, 'no Drive request may run on the UI thread')
    assert(token == 'access')
end
local network = {
    refreshToken = function(id, secret, token)
        worker_only('access')
        assert(id == 'client' and secret == 'secret' and token == 'refresh')
        return { access_token = 'access' }
    end,
    findFile = function(token, name, parent)
        worker_only(token)
        if name == 'KOReader_Sync' then
            assert(parent == 'SharedOptIn')
            return not absent and { id = 'private' } or nil
        end
        if name == 'annotations' then
            assert(parent == 'private')
            return { id = 'ann' }
        end
        if name == 'hash.json' then
            assert(parent == 'ann')
            if fail_lookup then return nil, 'failed lookup' end
            return { id = 'remote' }
        end
        if name == 'progress' then
            assert(parent == 'private')
            return { id = 'progress' }
        end
        if name == 'hash_progress.json' then
            assert(parent == 'progress')
            return { id = 'position' }
        end
        assert(name == 'vocabulary_builder.sqlite3' and parent == 'private')
        return { id = 'vocab', modifiedTime = '120' }
    end,
    downloadFileStream = function(token, id, path)
        worker_only(token)
        if id == 'remote' then
            put(path, 'partial')
            coroutine.yield() -- Connectivity remains stalled across a full UI turn.
            if fail_download then return false end
        end
        put(path, id)
        return true
    end,
    updateFile = function(token, id, path)
        worker_only(token)
        uploaded[id] = get(path)
        return not fail_upload
    end,
    createFolder = function(token, name, parent)
        worker_only(token)
        if name == 'KOReader_Sync' then
            assert(parent == 'SharedOptIn')
            return 'private'
        end
        assert(name == 'annotations' and parent == 'private')
        return 'ann'
    end,
    uploadFile = function(token, path, name, parent)
        worker_only(token)
        assert(name == 'hash.json' and parent == 'ann')
        uploaded.created = get(path)
        return true
    end,
}
local deps = {
    json = vim.json,
    network = network,
    logger = { warn = function() end },
    gettext = function(s) return s end,
    ['ui/time'] = { now = function() return now end, s = function(s) return s end },
    ['ui/uimanager'] = { scheduleIn = function(_, _, cb) table.insert(queue, cb) end },
    ['libs/libkoreader-lfs'] = {
        mkdir = function(p) return vim.uv.fs_mkdir(p, 448) end,
        rmdir = vim.uv.fs_rmdir,
        attributes = vim.uv.fs_stat,
    },
    ['ffi/util'] = {
        runInSubProcess = function(func)
            if fail_spawn then return false end
            child = coroutine.create(func)
            terminated = false
            return 42
        end,
        isSubProcessDone = function(pid)
            assert(pid == 42)
            return coroutine.status(child) == 'dead'
        end,
        terminateSubProcess = function(pid)
            assert(pid == 42)
            terminated = true -- Model an asynchronous kill that hasn't reaped the process yet.
        end,
    },
}
for name, dep in pairs(deps) do package.loaded[name] = dep end
local function tick()
    assert(table.remove(queue, 1), 'no UI poll scheduled')()
end
local function work()
    in_worker = true
    local ok, err = coroutine.resume(child)
    in_worker = false
    assert(ok, err)
end
local function reset()
    assert(not queue or #queue == 0, 'completed job must not schedule another poll')
    assert(#vim.fn.readdir(root) == 0, 'job left its staging directory behind')
    queue, child, now, current, applied, committed, uploaded = {}, nil, 0, true, nil, nil, {}
    fail_lookup, fail_download, fail_spawn, fail_upload, absent = nil, nil, nil, nil, nil
end
local function options()
    return {
        owner = 'reader', stage_root = root, account = 'account', parent = 'SharedOptIn', auth = auth,
        annotation_name = 'hash.json', want_progress = true, want_vocabulary = true,
        vocabulary_mtime = 100, parse_drive_time = tonumber,
        is_current = function() return current end,
        apply = function(result, paths)
            assert(not in_worker, 'book updates must happen on the UI thread')
            applied = result
            if result.progress then assert(get(paths.progress_in) == 'position') end
            if result.vocabulary and result.vocabulary.action == 'download' then
                assert(get(paths.vocabulary_in) == 'vocab')
            end
            if result.annotations then
                if result.annotations.id then assert(get(paths.annotation_in) == 'remote') end
                put(paths.annotation_out, 'snapshot')
                return { annotations = true }
            end
        end,
        committed = function(result, paths)
            assert(not in_worker)
            committed = result
            if result.annotations then assert(get(paths.annotation_out) == 'snapshot') end
        end,
    }
end
local function run()
    local ok, sync = pcall(require, 'open_sync')
    assert(ok, 'book-open sync needs a background job module')
    reset()
    sync.start(options())
    assert(child and not applied, 'start must schedule a worker, not run the fetch inline')
    work()
    tick()
    local input_handled = false
    deps['ui/uimanager']:scheduleIn(0, function() input_handled = true end)
    tick()
    tick()
    assert(input_handled and not applied, 'UI must run input while the fetch remains stalled')
    work()
    tick()
    assert(applied and not committed and sync.isWriting('account', 'SharedOptIn'), 'apply must start a separate worker for uploads')
    assert(not sync.isWriting('other', 'SharedOptIn') and not sync.isWriting('account', 'other'))
    work()
    tick()
    assert(uploaded.remote == 'snapshot' and committed.annotations, 'commit must acknowledge the exact uploaded bytes')

    reset()
    fail_lookup = true
    sync.start(options())
    work()
    tick()
    assert(applied and applied.progress and not applied.annotations and not committed, 'lookup failure must not trigger upload')

    reset()
    fail_download = true
    sync.start(options())
    work()
    work()
    tick()
    assert(applied and not applied.annotations and not committed, 'partial remote file must not enable an upload')

    reset()
    fail_upload = true
    sync.start(options())
    work()
    work()
    tick()
    work()
    tick()
    assert(committed and not committed.annotations, 'failed upload must not advance the snapshot')

    reset()
    absent = true
    sync.start(options())
    work()
    tick()
    assert(applied and not applied.sync_folder, 'fetch must not create Drive folders')
    work()
    tick()
    assert(uploaded.created == 'snapshot' and committed.annotation_folder == 'ann')

    reset()
    sync.start(options())
    work()
    current = false
    tick()
    assert(terminated and #vim.fn.readdir(root) == 1, 'stale job must keep staging until reaped')
    work()
    tick()
    assert(not applied, 'stale job results must never be applied')

    reset()
    sync.start(options())
    work()
    local replacement = options()
    replacement.owner = 'new-reader'
    replacement.apply = function(result) applied = result end
    sync.start(replacement)
    sync.cancel('reader') -- Closing the old reader must not cancel the new one.
    tick()
    assert(terminated and #vim.fn.readdir(root) == 1, 'replacement must wait for the old worker to be reaped')
    work()
    tick()
    assert(not applied and #vim.fn.readdir(root) == 1, 'old worker must not apply or delete replacement staging')
    work()
    work()
    tick()
    assert(applied and applied.annotations and not committed, 'replacement may apply once the old worker is gone')

    reset()
    sync.start(options())
    now = 1000
    tick()
    assert(terminated, 'a hung worker must have a deadline')
    work()
    work()
    tick()
    assert(not applied, 'timed-out results must not be applied')

    reset()
    fail_spawn = true
    sync.start(options())
    assert(not applied and not child and #queue == 0, 'spawn failure must not fall back to blocking I/O')
    reset()
end

local ok, err = pcall(run)
vim.fn.delete(root, 'rf')
assert(ok, err)
print('PASS: responsive input, background fetch/upload, scoped jobs, failures, deadlines, and cleanup')
