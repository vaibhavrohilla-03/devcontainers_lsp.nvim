local M = {}

---@param opts? devcontainer_lsp.Config
function M.setup(opts)
    require('devcontainer-lsp.config').setup(opts or {})
end

---@type table<string, true>
local warned = {}

--- Warn once per workspace so a stopped container does not spam on every LSP restart.
---@param reason? string
---@param root_dir string
local function maybe_warn(reason, root_dir)
    if not reason or warned[root_dir] then
        return
    end
    warned[root_dir] = true
    require('devcontainer-lsp.log')().notify.warn('%s: %s', reason, vim.fn.pathshorten(root_dir))
end

--- Handler for lspconfig on_new_config callback to run the LSP server in a running devcontainer.
---
--- If `root_dir` contains `.devcontainer/` and a matching container is running then `config.cmd`
--- is wrapped so that the server runs in the container with path translation. Otherwise the
--- configuration is left untouched.
---
---@param config vim.lsp.ClientConfig
---@param root_dir string
function M.on_new_config(config, root_dir)
    local log = require('devcontainer-lsp.log')()
    log.trace('on_new_config(%s): root_dir=%s', config.name, root_dir)

    if type(config.cmd) ~= 'table' then
        log.notify.error('Could not attach: config.cmd is not a table: %s at %s', config.name, root_dir)
        return
    end

    local attach_mod = require('devcontainer-lsp.attach')
    local exec = require('devcontainer-lsp.exec')

    local attach, reason = attach_mod.resolve(root_dir, config.name)
    if not attach then
        maybe_warn(reason, root_dir)
        return
    end

    local base_cmd = vim.list_slice(config.cmd)
    if not exec.probe(attach, base_cmd --[[@as string[] ]]) then
        maybe_warn('LSP server not available in devcontainer', root_dir)
        return
    end

    config.cmd = require('devcontainer-lsp.paths').setup(config, exec.cmd(attach, base_cmd --[[@as string[] ]]), attach)
    log.debug('on_new_config(%s): attached to container %s', config.name, attach.container_name)
end

---@return boolean
---@return string?
local function validate_cmd(cmd)
    if type(cmd) ~= 'table' or type(cmd[1]) ~= 'string' then
        return false, '`cmd` must be non-empty string[]'
    end
    if cmd[1] == 'devcontainer' then
        return false, '`cmd` should not run `devcontainer` cli'
    end
    return true
end

---@class devcontainer_lsp.make_cmd.opts
---@field no_local_fallback? boolean Run server without container as a fallback
---@field before_start? fun(config: vim.lsp.ClientConfig, attach: devcontainer_lsp.Attach) callback invoked after the container is resolved but before the server starts, can error() to stop

---@param get_cmd fun(config: vim.lsp.ClientConfig): string[]
---@param opts? devcontainer_lsp.make_cmd.opts
---@return fun(dispatchers: vim.lsp.rpc.Dispatchers, config: vim.lsp.ClientConfig): vim.lsp.rpc.PublicClient
local function make_lsp_cmd(get_cmd, opts)
    opts = opts or {}

    ---@param dispatchers vim.lsp.rpc.Dispatchers
    ---@param config vim.lsp.ClientConfig
    ---@return vim.lsp.rpc.PublicClient
    return function(dispatchers, config)
        vim.validate('config.root_dir', config.root_dir, 'string', 'At this point config.root_dir should have already been resolved')

        local base_cmd = get_cmd(config)
        vim.validate('cmd', base_cmd, validate_cmd)

        local rpc = require('devcontainer-lsp.lsp.rpc')
        local attach_mod = require('devcontainer-lsp.attach')
        local exec = require('devcontainer-lsp.exec')
        local paths = require('devcontainer-lsp.paths')

        local attach, reason = attach_mod.resolve(config.root_dir, config.name)
        if not attach then
            if opts.no_local_fallback then
                error(string.format('Could not attach to devcontainer: %s: %s', config.name, reason or 'not a workspace dir'))
            end
            maybe_warn(reason, config.root_dir)
            -- Byte-for-byte the same path nvim would take without the plugin.
            return rpc.cmd_to_rpc(config, base_cmd)(dispatchers)
        end

        if not exec.probe(attach, base_cmd) then
            maybe_warn('LSP server not available in devcontainer', config.root_dir)
            return rpc.cmd_to_rpc(config, base_cmd)(dispatchers)
        end

        if opts.before_start then
            opts.before_start(config, attach)
        end

        return paths.setup(config, exec.cmd(attach, base_cmd), attach)(dispatchers)
    end
end

---@alias devcontainer_lsp.ClientCmd string[]|(fun(config: vim.lsp.ClientConfig): string[])

--- Make `cmd` for vim.lsp.config that will start LSP server using the given command inside a devcontainer
---
--- This uses the function variant of `vim.lsp.ClientConfig.cmd`, to inspect the client configuration before
--- the LSP server is spawned. If there is no `.devcontainer/` in `root_dir` then `cmd` will be run locally.
--- Otherwise, if a matching devcontainer is already running, the LSP server will be run inside it with whole
--- RPC communication translated to fix filesystem paths. The plugin never starts containers.
---
--- Example usage:
--- ```lua
--- vim.lsp.config('clangd', { cmd = require('devcontainer-lsp').lsp_cmd({ 'clangd' }) })
--- ```
---
--- This integrates with `devcontainer_lsp.local_cmd` to allow using different `cmd` dynamically when the started
--- language server's `root_dir` is under specific directory, e.g.
--- ```lua
--- require('devcontainer_lsp.local_cmd').set('/some/root/dir', 'clangd', { 'clangd', '--query-driver=/usr/bin/arm-none-eabi-*' })
--- ```
--- Combined with 'exrc' option you can have per-directory local commands (just put the above in .nvim.lua).
---
---@param cmd devcontainer_lsp.ClientCmd
---@param opts? devcontainer_lsp.make_cmd.opts
---@return fun(dispatchers: vim.lsp.rpc.Dispatchers, config: vim.lsp.ClientConfig): vim.lsp.rpc.PublicClient
function M.lsp_cmd(cmd, opts)
    return make_lsp_cmd(function(config)
        -- Try to resolve local command registered for this directory
        local local_cmd = require('devcontainer-lsp.local_cmd')
        local used_cmd = local_cmd.get(config.root_dir, config.name) or cmd

        if vim.is_callable(used_cmd) then
            return used_cmd(config)
        end

        return used_cmd
    end, opts)
end

return M
