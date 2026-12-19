local augroup = vim.api.nvim_create_augroup('devcontainer-lsp', { clear = true })

local log_filetype_added = false

vim.api.nvim_create_user_command('DevcontainerLspLog', function(args)
    -- Delay requiring the log module so that user has time to configure logging settings before its loaded
    local log_path = require('devcontainer-lsp.log')().path
    if not log_filetype_added then
        log_filetype_added = true
        vim.filetype.add {
            filename = {
                [log_path] = 'devcontainer-lsp-log',
            },
        }
    end
    vim.cmd { cmd = 'edit', args = { log_path }, mods = args.smods }
end, { desc = 'devcontainer-lsp: open log' })

--- Resolve the running container for the workspace above cwd.
---@param client_name string
---@return devcontainer_lsp.Attach? attach
local function resolve_from_cwd(client_name)
    local attach = require('devcontainer-lsp.attach')
    local workspace_dir = attach.find_workspace_dir()
    if not workspace_dir then
        vim.notify('devcontainer-lsp: no .devcontainer directory found', vim.log.levels.ERROR)
        return
    end
    local resolved, reason = attach.resolve(workspace_dir, client_name)
    if not resolved then
        vim.notify('devcontainer-lsp: ' .. (reason or 'could not attach'), vim.log.levels.ERROR)
    end
    return resolved
end

vim.api.nvim_create_user_command('DevcontainerLspInfo', function()
    local attach = resolve_from_cwd('info')
    if attach then
        print(vim.inspect(attach))
    end
end, { desc = 'devcontainer-lsp: show resolved container info' })

vim.api.nvim_create_autocmd({ 'BufNew', 'BufReadPre', 'BufReadPost', 'BufAdd' }, {
    group = augroup,
    pattern = 'docker://*',
    callback = function(args)
        local log = require('devcontainer-lsp.log').plugin
        log.trace('%s matched docker:// for buf=%s', args.event, args.buf)
        if args.event == 'BufNew' then
            vim.bo[args.buf].buftype = 'nofile'
        elseif args.event == 'BufAdd' then
            vim.bo[args.buf].modifiable = false
        end
    end,
})
