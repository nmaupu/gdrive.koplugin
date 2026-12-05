-- Run from the plugin root: nvim --headless --clean -l tests/browse_order.lua
package.path = './?.lua;' .. package.path
package.loaded.json = vim.json
package.loaded.ltn12 = {}
local network = require('network')
local requested_url
network.request = function(request)
    requested_url = request.url
    return '{"files":[{"id":"chapter","name":"Chapter 2.cbz"}]}', 200
end

local function check(folder_id, expected_parent)
    local listing = assert(network.listFiles('test-token', folder_id))
    assert(requested_url:match('[?&]orderBy=name_natural[&]'), 'Drive must sort Browse results by natural name')
    assert(requested_url:find('q=%27' .. expected_parent .. '%27%20in%20parents', 1, true),
        'the sort must keep the requested parent folder')
    assert(listing.files[1].name == 'Chapter 2.cbz')
end

check(nil, 'root')
check('shared_folder', 'shared_folder')
print('PASS: natural name ordering for My Drive and nested folders')
