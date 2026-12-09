local augroup = vim.api.nvim_create_augroup('devcontainers', { clear = true })

local log_filetype_added = false

vim.api.nvim_create_user_command('DevcontainersLog', function(args)
    -- Delay requiring the log module so that user has time to configure logging settings before its loaded
    local log_path = require('devcontainers.log')().path
    if not log_filetype_added then
        log_filetype_added = true
        vim.filetype.add {
            filename = {
                [log_path] = 'devcontainers-log',
            },
        }
    end
    vim.cmd { cmd = 'edit', args = { log_path }, mods = args.smods }
end, { desc = 'devcontainers.nvim: open log' })

--- Resolve the running container for the workspace above cwd.
---@param client_name string
---@return devcontainers.Attach? attach
local function resolve_from_cwd(client_name)
    local attach = require('devcontainers.attach')
    local workspace_dir = attach.find_workspace_dir()
    if not workspace_dir then
        vim.notify('devcontainers.nvim: no .devcontainer directory found', vim.log.levels.ERROR)
        return
    end
    local resolved, reason = attach.resolve(workspace_dir, client_name)
    if not resolved then
        vim.notify('devcontainers.nvim: ' .. (reason or 'could not attach'), vim.log.levels.ERROR)
    end
    return resolved
end

vim.api.nvim_create_user_command('DevcontainersExec', function(args)
    local attach = resolve_from_cwd('exec')
    if not attach then
        return
    end
    local cmd = require('devcontainers.exec').exec_cmd(attach, args.fargs)
    local result = vim.system(cmd, { text = true }):wait()
    if result.stdout ~= '' then
        print(result.stdout)
    end
    if result.code ~= 0 then
        vim.notify(('devcontainers.nvim: command failed (code=%d): %s'):format(result.code, result.stderr), vim.log.levels.ERROR)
    end
end, { nargs = '+', desc = 'devcontainers.nvim: execute command in container' })

vim.api.nvim_create_user_command('DevcontainersInfo', function()
    local attach = resolve_from_cwd('info')
    if attach then
        print(vim.inspect(attach))
    end
end, { desc = 'devcontainers.nvim: show resolved container info' })

vim.api.nvim_create_autocmd({ 'BufNew', 'BufReadPre', 'BufReadPost', 'BufAdd' }, {
    group = augroup,
    pattern = 'docker://*',
    callback = function(args)
        local log = require('devcontainers.log').plugin
        log.trace('%s matched docker:// for buf=%s', args.event, args.buf)
        if args.event == 'BufNew' then
            vim.bo[args.buf].buftype = 'nofile'
        elseif args.event == 'BufAdd' then
            vim.bo[args.buf].modifiable = false
        end
    end,
})
