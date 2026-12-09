local M = {}

local config = require('devcontainers.config')
local utils = require('devcontainers.utils')

---@param attach devcontainers.Attach
---@param cmd string[]
---@param interactive boolean
---@return string[]
local function argv(attach, cmd, interactive)
    if config.attach.exec == 'devcontainer' then
        return utils.flatten(config.devcontainers_cli_cmd, 'exec', '--workspace-folder', attach.workspace_dir, cmd)
    end

    local args = { 'exec' }
    if interactive then
        table.insert(args, '-i')
    end
    if attach.remote_user then
        vim.list_extend(args, { '-u', attach.remote_user })
    end
    vim.list_extend(args, { '-w', attach.remote_dir, attach.container_id })
    vim.list_extend(args, cmd)
    return utils.flatten(config.docker_cmd, args)
end

--- Command for starting an LSP server inside the container.
---@param attach devcontainers.Attach
---@param server_cmd string[]
---@return string[]
function M.cmd(attach, server_cmd)
    local inner = vim.list_slice(server_cmd)
    -- The command runs in the container, so use the command name, not the host exepath.
    inner[1] = vim.fs.basename(inner[1])
    return argv(attach, inner, true)
end

--- Command for a user-provided command inside the container (no stdin passthrough).
---@param attach devcontainers.Attach
---@param cmd string[]
---@return string[]
function M.exec_cmd(attach, cmd)
    return argv(attach, cmd, false)
end

---@type table<string, boolean>
local probed = {}

--- Check once per workspace and server that the server can run in the container.
---@param attach devcontainers.Attach
---@param server_cmd string[]
---@return boolean
function M.probe(attach, server_cmd)
    if not config.attach.probe_server then
        return true
    end
    local key = attach.workspace_dir .. '\0' .. server_cmd[1]
    if probed[key] ~= nil then
        return probed[key]
    end
    local cmd = argv(attach, { vim.fs.basename(server_cmd[1]), '--help' }, false)
    local ok, result = pcall(function()
        return vim.system(cmd, { text = true }):wait(config.attach.timeout_ms)
    end)
    probed[key] = ok and result.code == 0
    if not probed[key] then
        require('devcontainers.log').exec.debug('Server probe failed in container: %s', table.concat(cmd, ' '))
    end
    return probed[key]
end

return M
