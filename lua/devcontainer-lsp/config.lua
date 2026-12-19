---@class devcontainer_lsp.AttachConfig
---@field enabled? boolean attach to running containers (default true)
---@field start? boolean must be false: this plugin never starts containers
---@field container? string|fun(workspace_dir: string): string? explicit container name/id
---@field user? string|fun(attach: devcontainer_lsp.Attach): string? user to run as
---@field remote_dir? string|fun(attach: devcontainer_lsp.Attach): string? workspace path inside the container
---@field timeout_ms? integer timeout for each docker command (default 2000)
---@field probe_server? boolean check that the server can run in the container before attaching (default true)

---@class devcontainer_lsp.MappingConfig
---@field outside_workspace? 'docker'|'host'|'keep' policy for server paths outside the workspace (default 'docker')
---@field boundary_aware? boolean match path prefixes on component boundaries (default true)

---@class devcontainer_lsp.Config
local default = {
    ---@type devcontainer_lsp.Logger.Config?
    log = {
        level = 'warn',
    },
    ---@type string?
    lsp_version = '3.17',
    ---@type string|string[]?
    docker_cmd = 'docker',
    -- Filter automatically-added LSP protocol extensions
    ---@type devcontainer_lsp.lsp.ExtensionsFilter?
    lsp_extensions_filter = nil,
    attach = {
        enabled = true,
        start = false,
        container = nil,
        user = nil,
        remote_dir = nil,
        timeout_ms = 2000,
        probe_server = true,
    },
    mapping = {
        outside_workspace = 'docker',
        boundary_aware = true,
    },
}

---@type devcontainer_lsp.Config
local config = vim.deepcopy(default, true)

---@class devcontainer_lsp.config: devcontainer_lsp.Config
local M = {}

function M.setup(opts)
    opts = opts or {}
    if opts.attach and opts.attach.start then
        error('devcontainer-lsp: attach.start is not supported, this plugin never starts containers')
    end
    local new = vim.tbl_deep_extend('force', default, opts)
    for key, _ in pairs(config) do
        config[key] = nil
    end
    for key, val in pairs(new) do
        config[key] = val
    end
end

---@type devcontainer_lsp.config
return setmetatable(M, {
    __index = config,
    __newindex = function()
        error('Trying to modify config table. Use config.setup().')
    end,
})
