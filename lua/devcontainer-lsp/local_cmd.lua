local M = {}

---@alias devcontainer_lsp.local_cmd.RootDirectory string
---@alias devcontainer_lsp.local_cmd.ClientName string

--- First by client name because matching it is faster, then we will iterate over directories
---@type table<devcontainer_lsp.local_cmd.ClientName, table<devcontainer_lsp.local_cmd.RootDirectory, devcontainer_lsp.ClientCmd>>
local storage = {}

---@param root_dir string
---@param client_name string
---@param cmd devcontainer_lsp.ClientCmd
function M.set(root_dir, client_name, cmd)
    storage[client_name] = storage[client_name] or {}
    storage[client_name][vim.fs.normalize(root_dir)] = cmd
end

---@param dir string
---@param client_name string
---@return devcontainer_lsp.ClientCmd?
function M.get(dir, client_name)
    local client_storage = storage[client_name]
    if not client_storage then
        return
    end
    dir = vim.fs.normalize(dir)
    for root_dir, cmd in pairs(client_storage) do
        if vim.startswith(dir, root_dir) then
            return cmd
        end
    end
end

return M
