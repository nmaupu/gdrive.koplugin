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

local requests = 0
local function mockPages(next_response, next_status)
    requests = 0
    network.request = function(request)
        requests = requests + 1
        if requests == 1 then
            assert(not request.url:find('pageToken=', 1, true))
            return '{"nextPageToken":"a+/=","files":[{"id":"one","name":"Chapter 2.cbz"}]}', 200
        end
        assert(request.url:find('pageToken=a%2B%2F%3D', 1, true), 'page token must be URL encoded')
        assert(request.url:find('orderBy=name_natural', 1, true), 'later pages must keep the same ordering')
        return next_response, next_status
    end
end
mockPages('{"files":[{"id":"one","name":"Chapter 2.cbz"},{"id":"two","name":"Chapter 10.cbz"}]}', 200)
local listing = assert(network.listFiles('test-token', 'shared_folder'))
assert(requests == 2 and #listing.files == 2 and listing.files[1].id == 'one' and listing.files[2].id == 'two',
    'Select all needs a single entry per file in Drive order, even if pages overlap')

mockPages('{}', 503)
assert(not network.listFiles('test-token', 'shared_folder'), 'a failed page must not be presented as a complete list')
mockPages('{"nextPageToken":"a+/=","files":[]}', 200)
assert(not network.listFiles('test-token', 'shared_folder') and requests == 2, 'reject a repeated page token')
print('PASS: natural order, Drive pagination, encoded tokens, and incomplete listing failures')
