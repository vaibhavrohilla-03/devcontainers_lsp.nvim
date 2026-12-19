local config = require('devcontainer-lsp.config')
local attach = require('devcontainer-lsp.attach')

---@param fn fun(cmd: string[]): { code?: integer, stdout?: string, stderr?: string }?
local function stub_system(fn)
    local original = vim.system
    vim.system = function(cmd)
        local result = fn(cmd) or {}
        return {
            wait = function()
                return {
                    code = result.code or 0,
                    stdout = result.stdout or '',
                    stderr = result.stderr or '',
                    signal = 0,
                }
            end,
        }
    end
    return function()
        vim.system = original
    end
end

---@param data table
local function inspect_json(data)
    return { stdout = vim.json.encode({ data }) }
end

---@param cmd string[]
---@param needle string
local function has(cmd, needle)
    return table.concat(cmd, ' '):find(needle, 1, true) ~= nil
end

---@return string
local function make_workspace()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir .. '/.devcontainer', 'p')
    return dir
end

---@param overrides? table
---@return table
local function container(overrides)
    return vim.tbl_deep_extend('force', {
        Id = 'cid',
        Name = '/test-container',
        Created = '2024-01-01T00:00:00Z',
        State = { Running = true },
        Mounts = {},
        Config = { Labels = {} },
    }, overrides or {})
end

describe('attach', function()
    local restore

    before_each(function()
        config.setup {}
    end)

    after_each(function()
        if restore then
            restore()
            restore = nil
        end
    end)

    describe('workspace mapping', function()
        it('maps an exact mount source', function()
            local ws = make_workspace()
            restore = stub_system(function(cmd)
                if has(cmd, ' ps ') or cmd[2] == 'ps' then
                    return { stdout = 'cid\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container { Mounts = { { Source = ws, Destination = '/workspace', Type = 'bind' } } })
                end
            end)

            local resolved, reason = attach.resolve(ws, 'test')
            assert.is_nil(reason)
            assert.is_truthy(resolved)
            assert.same('/workspace', resolved.remote_dir)
            assert.same('test-container', resolved.container_name)
            assert.same('cid', resolved.container_id)
        end)

        it('maps a workspace nested under a mount source', function()
            local root = make_workspace()
            local ws = root .. '/sub'
            vim.fn.mkdir(ws .. '/.devcontainer', 'p')
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    return { stdout = 'cid\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container { Mounts = { { Source = root, Destination = '/workspaces', Type = 'bind' } } })
                end
            end)

            local resolved = assert(attach.resolve(ws, 'test'))
            assert.same('/workspaces/sub', resolved.remote_dir)
        end)

        it('uses the longest matching mount', function()
            local root = make_workspace()
            local ws = root .. '/sub'
            vim.fn.mkdir(ws .. '/.devcontainer', 'p')
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    return { stdout = 'cid\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container {
                        Mounts = {
                            { Source = root, Destination = '/short', Type = 'bind' },
                            { Source = ws, Destination = '/long', Type = 'bind' },
                        },
                    })
                end
            end)

            local resolved = assert(attach.resolve(ws, 'test'))
            assert.same('/long', resolved.remote_dir)
        end)

        it('matches a symlinked mount source', function()
            local real = make_workspace()
            vim.fn.mkdir(real .. '/sub/.devcontainer', 'p')
            local link = vim.fn.tempname()
            assert(vim.uv.fs_symlink(real, link))
            local ws = link .. '/sub'
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    return { stdout = 'cid\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container { Mounts = { { Source = real, Destination = '/workspace', Type = 'bind' } } })
                end
            end)

            local resolved = assert(attach.resolve(ws, 'test'))
            assert.same('/workspace/sub', resolved.remote_dir)
        end)

        it('falls back to metadata workspaceFolder', function()
            local ws = make_workspace()
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    return { stdout = 'cid\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container {
                        Config = { Labels = { ['devcontainer.metadata'] = vim.json.encode({ { workspaceFolder = '/meta/ws' } }) } },
                    })
                end
            end)

            local resolved = assert(attach.resolve(ws, 'test'))
            assert.same('/meta/ws', resolved.remote_dir)
        end)

        it('fails when no mount and no metadata match', function()
            local ws = make_workspace()
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    return { stdout = 'cid\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container())
                end
            end)

            local resolved, reason = attach.resolve(ws, 'test')
            assert.is_nil(resolved)
            assert.is_truthy(reason)
        end)
    end)

    describe('user precedence', function()
        local function resolve_with(cfg, data)
            local ws = make_workspace()
            config.setup { attach = cfg }
            data = vim.tbl_deep_extend('force', { Mounts = { { Source = ws, Destination = '/workspace' } } }, data)
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    return { stdout = 'cid\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container(data))
                end
            end)
            return assert(attach.resolve(ws, 'test'))
        end

        it('prefers the configured user', function()
            local resolved = resolve_with({ user = 'cfguser' }, {
                Config = { User = 'cuser', Labels = { ['devcontainer.metadata'] = vim.json.encode({ { remoteUser = 'muser' } }) } },
            })
            assert.same('cfguser', resolved.remote_user)
        end)

        it('prefers metadata remoteUser over Config.User', function()
            local resolved = resolve_with({}, {
                Config = { User = 'cuser', Labels = { ['devcontainer.metadata'] = vim.json.encode({ { remoteUser = 'muser' } }) } },
            })
            assert.same('muser', resolved.remote_user)
        end)

        it('falls back to Config.User', function()
            local resolved = resolve_with({}, { Config = { User = 'cuser', Labels = {} } })
            assert.same('cuser', resolved.remote_user)
        end)

        it('leaves the user nil when unknown', function()
            local resolved = resolve_with({}, { Config = { Labels = {} } })
            assert.is_nil(resolved.remote_user)
        end)

        it('treats an empty Config.User as unset', function()
            local resolved = resolve_with({}, { Config = { User = '', Labels = {} } })
            assert.is_nil(resolved.remote_user)
        end)
    end)

    describe('container discovery', function()
        it('prefers the devcontainer label over the container name', function()
            local ws = make_workspace()
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    if has(cmd, 'label=devcontainer.local_folder=') then
                        return { stdout = 'label-id\n' }
                    elseif has(cmd, 'name=^/') then
                        return { stdout = 'name-id\n' }
                    end
                    return { stdout = '' }
                elseif cmd[2] == 'inspect' then
                    local id = cmd[#cmd]
                    return inspect_json(container {
                        Id = id,
                        Name = '/' .. id,
                        Mounts = { { Source = ws, Destination = '/workspace' } },
                    })
                end
            end)

            local resolved = assert(attach.resolve(ws, 'test'))
            assert.same('label-id', resolved.container_id)
        end)

        it('uses the newest container when several match', function()
            local ws = make_workspace()
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    if has(cmd, 'label=devcontainer.local_folder=') then
                        return { stdout = 'old\nnew\n' }
                    end
                    return { stdout = '' }
                elseif cmd[2] == 'inspect' then
                    local id = cmd[#cmd]
                    local created = id == 'old' and '2020-01-01T00:00:00Z' or '2025-01-01T00:00:00Z'
                    return inspect_json(container {
                        Id = id,
                        Name = '/' .. id,
                        Created = created,
                        Mounts = { { Source = ws, Destination = '/workspace' } },
                    })
                end
            end)

            local resolved = assert(attach.resolve(ws, 'test'))
            assert.same('new', resolved.container_id)
        end)

        it('never picks a non-running container', function()
            local ws = make_workspace()
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    return { stdout = 'cid\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container { State = { Running = false } })
                end
            end)

            local resolved, reason = attach.resolve(ws, 'test')
            assert.is_nil(resolved)
            assert.is_truthy(reason)
        end)

        it('scans mounts as a last resort', function()
            local ws = make_workspace()
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    if has(cmd, 'label=') or has(cmd, 'name=^/') then
                        return { stdout = '' }
                    end
                    return { stdout = 'mounted-id\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container {
                        Id = 'mounted-id',
                        Name = '/mounted',
                        Mounts = { { Source = ws, Destination = '/workspace', Type = 'bind' } },
                    })
                end
            end)

            local resolved = assert(attach.resolve(ws, 'test'))
            assert.same('mounted-id', resolved.container_id)
        end)

        it('treats an explicit container as authoritative', function()
            local ws = make_workspace()
            config.setup { attach = { container = 'explicit' } }
            restore = stub_system(function(cmd)
                if cmd[2] == 'ps' then
                    return { stdout = 'other-id\n' }
                elseif cmd[2] == 'inspect' then
                    return inspect_json(container { Id = 'explicit', Name = '/explicit', State = { Running = false } })
                end
            end)

            local resolved = attach.resolve(ws, 'test')
            assert.is_nil(resolved)
        end)
    end)
end)
