-- Run from the plugin root: nvim --headless --clean -l tests/download_network.lua
package.path = './?.lua;' .. package.path
package.loaded.json = vim.json
package.loaded.ltn12 = {} -- the existing buffered API is not used here
local https = {}
package.loaded['ssl.https'] = https
local network = require('network')
local path = vim.fn.tempname()

local function read_file()
    local f = assert(io.open(path, 'rb'))
    local body = f:read('*a')
    f:close()
    return body
end

local ok, err = pcall(function()
    local first = string.rep('a', 65536)
    https.request = function(req)
        assert(req.url == 'https://www.googleapis.com/drive/v3/files/test_id?alt=media')
        assert(req.headers.Authorization == 'Bearer test-token')
        assert(req.sink(first))
        assert(read_file() == first, 'file data must be staged before the request returns')
        assert(req.sink('tail'))
        assert(req.sink(nil))
        return 1, 200, { ['content-length'] = tostring(#first + 4) }
    end
    assert(network.downloadFileStream('test-token', 'test_id', path))
    assert(read_file() == first .. 'tail', 'successful stream must preserve all bytes')

    https.request = function(req)
        assert(req.sink(nil))
        return 1, 200, { ['content-length'] = '0' }
    end
    assert(network.downloadFileStream('test-token', 'test_id', path), 'empty file should succeed')
    assert(read_file() == '')

    https.request = function(req)
        assert(req.sink('error page'))
        assert(req.sink(nil))
        return 1, 403, {}
    end
    assert(not network.downloadFileStream('test-token', 'test_id', path), 'HTTP errors cannot publish a file')

    https.request = function(req)
        assert(req.sink('partial'))
        return nil, 'connection closed'
    end
    assert(not network.downloadFileStream('test-token', 'test_id', path), 'an interrupted transfer cannot succeed')

    https.request = function(req)
        assert(req.sink('short'))
        assert(req.sink(nil))
        return 1, 200, { ['content-length'] = '10' }
    end
    assert(not network.downloadFileStream('test-token', 'test_id', path), 'a short body cannot succeed')

    https.request = function(req)
        assert(req.sink('short'))
        assert(req.sink(nil))
        return 1, 200, {}
    end
    assert(not network.downloadFileStream('test-token', 'test_id', path, 10),
        'an early close without Content-Length must still fail when the listing provided a size')
    assert(network.downloadFileStream('test-token', 'test_id', path),
        'a successful response with no available size must still be accepted')
    assert(not network.downloadFileStream('test-token', 'test_id', path .. '/file'), 'an unwritable path must fail')

    if vim.uv.fs_stat('/dev/full') then
        https.request = function(req)
            if not req.sink(first) then return nil, 'disk full' end
            req.sink(nil)
            return 1, 200, {}
        end
        assert(not network.downloadFileStream('test-token', 'test_id', '/dev/full'), 'a write failure must not succeed')
    end
end)
os.remove(path)
assert(ok, err)
print('PASS: incremental writes, empty file, HTTP and connection errors, short body, and disk errors')
