---@param dir string
---@return string[]
local function lua_files(dir)
    return vim.fs.find(function(name)
        return name:match('%.lua$') ~= nil
    end, { path = dir, type = 'file', limit = math.huge })
end

describe('no container lifecycle', function()
    local config = require('devcontainer-lsp.config')
    local restore_system

    before_each(function()
        config.setup {}
    end)

    after_each(function()
        if restore_system then
            restore_system()
            restore_system = nil
        end
    end)

    it('runs the LSP server with docker exec when attaching', function()
        local ws = vim.fn.tempname()
        vim.fn.mkdir(ws .. '/.devcontainer', 'p')
        config.setup { attach = { container = 'mycont', remote_dir = '/remote', probe_server = false } }

        local original_system = vim.system
        vim.system = function(cmd)
            local out = { code = 0, stdout = '', stderr = '', signal = 0 }
            if cmd[2] == 'inspect' then
                out.stdout = vim.json.encode {
                    {
                        Id = 'cid',
                        Name = '/mycont',
                        Created = '2024-01-01T00:00:00Z',
                        State = { Running = true },
                        Mounts = {},
                        Config = { Labels = {} },
                    },
                }
            end
            return { wait = function() return out end }
        end
        restore_system = function() vim.system = original_system end

        local captured
        local original_start = vim.lsp.rpc.start
        vim.lsp.rpc.start = function(cmd, _, opts)
            captured = { cmd = cmd, opts = opts }
            return {
                request = function() end,
                notify = function() end,
                is_closing = function() return false end,
                terminate = function() end,
            }
        end

        local ok, err = pcall(function()
            local lsp_cmd = require('devcontainer-lsp').lsp_cmd({ 'clangd', '--background-index' })
            lsp_cmd({
                notification = function() end,
                server_request = function() end,
                on_exit = function() end,
                on_error = function() end,
            }, { name = 'clangd', root_dir = ws })
        end)
        vim.lsp.rpc.start = original_start

        assert.is_true(ok, err)
        assert.same({ 'docker', 'exec', '-i', '-w', '/remote', 'cid', 'clangd', '--background-index' }, captured.cmd)
    end)

    it('refuses attach.start = true', function()
        local ok, err = pcall(require('devcontainer-lsp.config').setup, { attach = { start = true } })
        assert.is_false(ok)
        assert.is_truthy(tostring(err):find('never starts containers', 1, true))
    end)

    it('never invokes lifecycle commands in the source', function()
        local root = vim.fn.getcwd()
        local files = lua_files(root .. '/lua')
        vim.list_extend(files, lua_files(root .. '/plugin'))
        assert.is_true(#files > 0)

        local forbidden = {
            'ensure_up',
            'devcontainer_up',
            'container_is_running',
            'devcontainer-lsp%.cache',
            'docker%.events',
            "['\"]up['\"]",
            "['\"]start['\"]",
            "['\"]stop['\"]",
            "['\"]down['\"]",
            "['\"]rm['\"]",
            "['\"]kill['\"]",
            'detached%s*=%s*true',
        }

        for _, file in ipairs(files) do
            for i, line in ipairs(vim.fn.readfile(file)) do
                for _, pattern in ipairs(forbidden) do
                    if line:match(pattern) then
                        error(('%s:%d matches %q: %s'):format(file, i, pattern, line))
                    end
                end
            end
        end
    end)

    it('leaves the command untouched when there is no .devcontainer', function()
        local cmd = { 'clangd', '--background-index' }
        local captured
        local original = vim.lsp.rpc.start
        vim.lsp.rpc.start = function(start_cmd, _, opts)
            captured = { cmd = start_cmd, opts = opts }
            return {
                request = function() end,
                notify = function() end,
                is_closing = function() return false end,
                terminate = function() end,
            }
        end

        local ok, err = pcall(function()
            local lsp_cmd = require('devcontainer-lsp').lsp_cmd(cmd)
            lsp_cmd({
                notification = function() end,
                server_request = function() end,
                on_exit = function() end,
                on_error = function() end,
            }, {
                name = 'clangd',
                root_dir = vim.fn.tempname(),
                cmd_cwd = '/some/cwd',
                cmd_env = { A = 'B' },
            })
        end)
        vim.lsp.rpc.start = original

        assert.is_true(ok, err)
        assert.is_truthy(captured)
        assert.same({ 'clangd', '--background-index' }, captured.cmd)
        assert.same({ 'clangd', '--background-index' }, cmd)
        assert.same('/some/cwd', captured.opts.cwd)
        assert.same({ A = 'B' }, captured.opts.env)
        assert.is_not_truthy(captured.opts.detached)
    end)
end)
