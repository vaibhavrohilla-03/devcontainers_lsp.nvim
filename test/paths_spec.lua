local config = require('devcontainer-lsp.config')
local paths = require('devcontainer-lsp.paths')

---@type devcontainer_lsp.Attach
local attach = {
    workspace_dir = '/host/ws',
    remote_dir = '/workspaces/ws',
    container_id = 'cid',
    container_name = 'cont',
}

describe('paths', function()
    before_each(function()
        config.setup { mapping = { outside_workspace = 'keep' } }
    end)

    it('maps the workspace root and children in both directions', function()
        local m = paths.make_mappers(attach)
        assert.same('file:///host/ws', m.server2client('file:///workspaces/ws'))
        assert.same('file:///host/ws/a/b.lua', m.server2client('file:///workspaces/ws/a/b.lua'))
        assert.same('file:///workspaces/ws/a/b.lua', m.client2server('file:///host/ws/a/b.lua'))
    end)

    it('normalizes a trailing slash on the remote dir', function()
        local m = paths.make_mappers(vim.tbl_extend('force', attach, { remote_dir = '/workspaces/ws/' }))
        assert.same('file:///host/ws/x', m.server2client('file:///workspaces/ws/x'))
    end)

    it('does not match a sibling with a common prefix', function()
        local m = paths.make_mappers(attach)
        assert.is_nil(m.server2client('file:///workspaces/ws2/x.lua'))
        assert.is_nil(m.client2server('file:///host/ws2/x.lua'))
    end)

    it('keeps the old bare-prefix matching when boundary_aware = false', function()
        config.setup { mapping = { boundary_aware = false, outside_workspace = 'keep' } }
        local m = paths.make_mappers(attach)
        assert.same('file:///workspaces/ws2/x.lua', m.client2server('file:///host/ws2/x.lua'))
    end)

    it('leaves non-file schemes alone', function()
        local m = paths.make_mappers(attach)
        assert.is_nil(m.server2client('untitled:Untitled-1'))
    end)

    it('translates docker:// buffers to container paths', function()
        local m = paths.make_mappers(attach)
        assert.same('file:///opt/include/x.h', m.client2server('docker://cont/opt/include/x.h'))
    end)

    it('keeps container paths outside the workspace with the keep policy', function()
        local m = paths.make_mappers(attach)
        assert.is_nil(m.server2client('file:///usr/include/stdio.h'))
    end)

    it('keeps existing host paths with the host policy', function()
        local file = vim.fn.tempname()
        vim.fn.writefile({ 'x' }, file)
        config.setup { mapping = { outside_workspace = 'host' } }
        local m = paths.make_mappers(attach)
        assert.is_nil(m.server2client(vim.uri_from_fname(file)))
    end)

    it('keeps container paths when no docker:// handler is available', function()
        config.setup { mapping = { outside_workspace = 'docker' } }
        local m = paths.make_mappers(attach)
        assert.is_nil(m.server2client('file:///usr/include/stdio.h'))
    end)
end)
