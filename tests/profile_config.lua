-- Run from the plugin root: nvim --headless --clean -l tests/profile_config.lua
package.path = './?.lua;' .. package.path
package.loaded.json = vim.json
package.loaded.gettext = function(s) return s end
local dir = vim.fn.tempname()
local function put(path, content)
    vim.fn.mkdir(vim.fs.dirname(dir .. '/' .. path), 'p')
    assert(vim.fn.writefile({ content }, dir .. '/' .. path) == 0)
end

local ok, err = pcall(function()
    local profiles = require('profiles')
    local initial = assert(profiles.load(dir))
    assert(initial.implicit and initial.names[1] == 'Default' and initial.profiles.Default.account == 'default')
    assert(initial.profiles.Default.sync_parent == 'root' and initial.profiles.Default.folder_id == nil)

    put('config.json', [[{"profiles":{"Z work":{"account":"work","folder_id":"shared_2","sync_in_profile_folder":true},"Books":{"folder_id":"shared_1"}}}]])
    local config = assert(profiles.load(dir))
    assert(not config.implicit and table.concat(config.names, ',') == 'Books,Z work')
    assert(config.profiles.Books.account == 'default' and config.profiles.Books.folder_id == 'shared_1')
    assert(config.profiles.Books.sync_parent == 'root')
    assert(config.profiles['Z work'].sync_parent == 'shared_2')
    for _, invalid in ipairs({ '[', '{}', '{"profiles":{}}', '{"profiles":[{}]}',
        '{"profiles":{"x":{"account":"../default"}}}', '{"profiles":{"x":{"account":false}}}',
        '{"profiles":{"x":{"folder_id":"https://drive.google.com/folder"}}}',
        '{"profiles":{"x":{"sync_in_profile_folder":"true"}}}',
    }) do
        put('config.json', invalid)
        local bad, message = profiles.load(dir)
        assert(not bad and message:find('config.json', 1, true), 'accepted bad config: ' .. invalid)
    end

    put('client_id.json', '{"installed":{"client_id":"old","client_secret":"old-secret"}}')
    put('refresh_token.txt', 'old-token')
    local missing, message = profiles.loadCredentials(dir, 'default')
    assert(not missing and message:find('/accounts/default/client_id.json', 1, true), 'legacy files must not be used')
    put('accounts/default/client_id.json', '{"installed":{"client_id":"desktop","client_secret":"secret"}}')
    missing, message = profiles.loadCredentials(dir, 'default')
    assert(not missing and message:find('/accounts/default/refresh_token.txt', 1, true))
    put('accounts/default/refresh_token.txt', '  test-default-token  ')
    local default = assert(profiles.loadCredentials(dir, 'default'))
    assert(default.client_id == 'desktop' and default.client_secret == 'secret' and default.refresh_token == 'test-default-token')
    assert(not profiles.loadCredentials(dir, 'missing'), 'an unknown account must not use default credentials')
    assert(not profiles.loadCredentials(dir, '../'), 'account names must not traverse paths')
    put('accounts/work/client_id.json', '{"web":{"client_id":"web","client_secret":"secret"}}')
    put('accounts/work/refresh_token.txt', 'test-work-token')
    assert(assert(profiles.loadCredentials(dir, 'work')).refresh_token == 'test-work-token')
    put('accounts/work/refresh_token.txt', 'invalid token')
    assert(not profiles.loadCredentials(dir, 'work'))
    put('accounts/work/client_id.json', '{"web":"invalid"}')
    assert(not profiles.loadCredentials(dir, 'work'))
end)
vim.fn.delete(dir, 'rf')
assert(ok, err)
print('PASS: profile schema, sync routing, account credentials, and no legacy fallback')
