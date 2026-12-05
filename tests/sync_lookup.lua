-- Run from the plugin root: nvim --headless --clean -l tests/sync_lookup.lua
package.path = './?.lua;' .. package.path
package.loaded.json = vim.json
package.loaded.ltn12 = { sink = {}, source = {} }
local network = require('network')
local function respond(body, code)
    network.request = function() return body, code end
end
respond('{"files":[]}', 200)
local file, err = network.findFile('access', 'book.json', 'parent')
assert(not file and not err, 'an empty list confirms absence')

for _, response in ipairs({
    { '{"error":{"code":403}}', 403 }, { '', 'timeout' }, { '', 200 },
    { '{"files":[false]}', 200 }, { '{"files":{"bad":true}}', 200 },
}) do
    respond(response[1], response[2])
    local missing, failure = network.findFile('access', 'book.json', 'parent')
    assert(not missing and failure, 'a failed Drive lookup must not look like a missing file')
end
respond('{"files":[{"id":"remote"}]}', 200)
assert(network.findFile('access', 'book.json', 'parent').id == 'remote')
print('PASS: Drive lookup distinguishes missing files from failures')
