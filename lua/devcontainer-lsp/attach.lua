local M = {}

local config = require('devcontainer-lsp.config')
local docker = require('devcontainer-lsp.docker')
local log = require('devcontainer-lsp.log').attach
local utils = require('devcontainer-lsp.utils')

---@class devcontainer_lsp.Attach
---@field workspace_dir string host path, normalized
---@field container_id string
---@field container_name string docker name without leading '/'
---@field remote_dir string workspace path inside the container
---@field remote_user? string
---@field config_path? string

---@param dir string?
---@return boolean
function M.is_workspace_dir(dir)
    return dir ~= nil and vim.uv.fs_stat(vim.fs.joinpath(dir, '.devcontainer')) ~= nil
end

---@param dir? string defaults to cwd
---@return string? workspace directory containing .devcontainer/
function M.find_workspace_dir(dir)
    local found = vim.fs.find('.devcontainer', {
        upward = true,
        type = 'directory',
        path = dir or vim.fn.getcwd(0),
    })
    if #found ~= 0 then
        return vim.fs.dirname(found[1])
    end
end

--- Return the normalized path plus its realpath form (when it exists).
---@param path string
---@return string[]
local function path_variants(path)
    local normalized = vim.fs.normalize(path)
    local variants = { normalized }
    local real = vim.uv.fs_realpath(normalized)
    if real then
        real = vim.fs.normalize(real)
        if real ~= normalized then
            table.insert(variants, real)
        end
    end
    return variants
end

---@param args string[]
---@return string[]
local function ps_running(args)
    local cmd = utils.flatten(config.docker_cmd, 'ps', '--filter', 'status=running', args)
    local ok, result = pcall(function()
        return vim.system(cmd, { text = true }):wait(config.attach.timeout_ms)
    end)
    if not ok or result.code ~= 0 then
        log.debug('docker ps failed: %s', ok and result.stderr or result)
        return {}
    end
    local ids = {}
    for line in result.stdout:gmatch('[^\r\n]+') do
        line = vim.trim(line)
        if line ~= '' then
            table.insert(ids, line)
        end
    end
    return ids
end

---@param data devcontainer.docker.Inspect
---@param workspace_dir string
---@return boolean
local function mount_matches(data, workspace_dir)
    local ws_variants = path_variants(workspace_dir)
    for _, mount in ipairs(data.Mounts or {}) do
        if type(mount.Source) == 'string' then
            for _, source in ipairs(path_variants(mount.Source)) do
                for _, ws in ipairs(ws_variants) do
                    if ws == source or ws:sub(1, #source + 1) == source .. '/' then
                        return true
                    end
                end
            end
        end
    end
    return false
end

--- Pick a single running container out of candidate ids.
---@param ids string[]
---@param predicate? fun(data: devcontainer.docker.Inspect): boolean
---@param reason string
---@return string? id
local function pick(ids, predicate, reason)
    local seen = {}
    local candidates = {}
    for _, id in ipairs(ids) do
        if not seen[id] then
            seen[id] = true
            local data = docker.inspect(id, { timeout = config.attach.timeout_ms })
            -- Re-check State.Running: the container may have died since `docker ps`.
            if data and vim.tbl_get(data, 'State', 'Running') and (not predicate or predicate(data)) then
                table.insert(candidates, data)
            end
        end
    end
    if #candidates == 0 then
        return nil
    elseif #candidates == 1 then
        return candidates[1].Id
    end

    local configured = config.attach.container
    if type(configured) == 'string' then
        local name = configured:gsub('^/', '')
        for _, data in ipairs(candidates) do
            if data.Id == configured or (data.Name or ''):gsub('^/', '') == name then
                return data.Id
            end
        end
    end

    table.sort(candidates, function(a, b)
        return (a.Created or '') > (b.Created or '')
    end)
    log.warn('Multiple running containers match %s, using newest: %s', reason, (candidates[1].Name or '?'):gsub('^/', ''))
    return candidates[1].Id
end

---@param workspace_dir string
---@return string? id
local function find_container(workspace_dir)
    local configured = config.attach.container
    if vim.is_callable(configured) then
        configured = configured(workspace_dir)
    end
    if configured then
        -- Explicit container is authoritative: never guess another one.
        local data = docker.inspect(configured, { timeout = config.attach.timeout_ms })
        return data and vim.tbl_get(data, 'State', 'Running') and data.Id or nil
    end

    local variants = path_variants(workspace_dir)

    -- 1. devcontainer label
    local ids = {}
    for _, ws in ipairs(variants) do
        vim.list_extend(ids, ps_running { '--filter', 'label=devcontainer.local_folder=' .. ws, '--format', '{{.ID}}' })
    end
    local id = pick(ids, nil, 'devcontainer label')
    if id then
        return id
    end

    -- 2. name convention
    ids = {}
    for _, ws in ipairs(variants) do
        vim.list_extend(ids, ps_running { '--filter', 'name=^/' .. vim.fs.basename(ws) .. '$', '--format', '{{.ID}}' })
    end
    id = pick(ids, nil, 'container name')
    if id then
        return id
    end

    -- 3. mount scan (last resort, slower)
    return pick(ps_running { '--format', '{{.ID}}' }, function(data)
        return mount_matches(data, workspace_dir)
    end, 'workspace mount')
end

---@param data devcontainer.docker.Inspect
---@return table<string, any>
local function metadata(data)
    local raw = vim.tbl_get(data, 'Config', 'Labels', 'devcontainer.metadata')
    if type(raw) ~= 'string' then
        return {}
    end
    local ok, decoded = pcall(vim.json.decode, raw)
    if not ok or type(decoded) ~= 'table' then
        log.warn('Could not decode devcontainer.metadata label')
        return {}
    end
    -- Entries are ordered, later entries override earlier ones.
    local merged = {}
    for _, entry in ipairs(decoded) do
        if type(entry) == 'table' then
            for key, value in pairs(entry) do
                merged[key] = value
            end
        end
    end
    return merged
end

--- Map the host workspace directory to its path inside the container.
---@param mounts table[]
---@param workspace_dir string
---@return string? remote_dir
local function map_workspace(mounts, workspace_dir)
    local ws_variants = path_variants(workspace_dir)
    local best
    local tie = false
    for _, mount in ipairs(mounts) do
        local source, destination = mount.Source, mount.Destination
        if type(source) == 'string' and type(destination) == 'string' then
            destination = vim.fs.normalize(destination)
            for _, src in ipairs(path_variants(source)) do
                for _, ws in ipairs(ws_variants) do
                    local suffix
                    if ws == src then
                        suffix = ''
                    elseif ws:sub(1, #src + 1) == src .. '/' then
                        suffix = ws:sub(#src + 1)
                    end
                    if suffix then
                        local remote = destination .. suffix
                        if not best or #src > #best.source then
                            best = { source = src, remote_dir = remote }
                            tie = false
                        elseif #src == #best.source and remote ~= best.remote_dir then
                            tie = true
                        end
                    end
                end
            end
        end
    end
    if tie then
        log.warn('Multiple workspace mounts match %s, using %s', workspace_dir, best.remote_dir)
    end
    return best and best.remote_dir
end

---@param data devcontainer.docker.Inspect
---@param meta table<string, any>
---@param attach devcontainer_lsp.Attach
---@return string?
local function resolve_user(data, meta, attach)
    local user = config.attach.user
    if vim.is_callable(user) then
        user = user(attach)
    end
    user = user or meta.remoteUser or vim.tbl_get(data, 'Config', 'User')
    -- Config.User is "" when unset
    if user ~= nil and user ~= '' then
        return user
    end
end

---@param workspace_dir string
---@param data devcontainer.docker.Inspect
---@return devcontainer_lsp.Attach? attach
---@return string? reason
local function make_attach(workspace_dir, data)
    if not data.Id then
        return nil, 'docker inspect returned no container id'
    end

    local name = (data.Name or data.Id):gsub('^/', '')
    local meta = metadata(data)

    local remote_dir = map_workspace(data.Mounts or {}, workspace_dir)
    if not remote_dir then
        local folder = meta.workspaceFolder
        if type(folder) == 'string' and vim.startswith(folder, '/') then
            remote_dir = folder
        end
    end

    ---@type devcontainer_lsp.Attach
    local attach = {
        workspace_dir = workspace_dir,
        container_id = data.Id,
        container_name = name,
        remote_dir = remote_dir, ---@diagnostic disable-line:assign-type-mismatch
    }

    local configured_dir = config.attach.remote_dir
    if vim.is_callable(configured_dir) then
        configured_dir = configured_dir(attach)
    end
    if configured_dir then
        attach.remote_dir = configured_dir
    end

    if not attach.remote_dir then
        return nil, string.format('could not determine workspace path in container %s', name)
    end
    attach.remote_dir = vim.fs.normalize(attach.remote_dir)
    attach.remote_user = resolve_user(data, meta, attach)
    attach.config_path = vim.tbl_get(data, 'Config', 'Labels', 'devcontainer.config_file')
    return attach
end

--- Resolve the running container for a workspace. Never starts anything.
---@param workspace_dir string?
---@param client_name string
---@return devcontainer_lsp.Attach? attach
---@return string? reason nil when there is simply nothing to attach to
function M.resolve(workspace_dir, client_name)
    if not config.attach.enabled or not M.is_workspace_dir(workspace_dir) then
        return nil
    end
    workspace_dir = vim.fs.normalize(workspace_dir --[[@as string]])

    log.trace('resolve(%s): workspace_dir=%s', client_name, workspace_dir)

    local id = find_container(workspace_dir)
    if not id then
        return nil, string.format('no running devcontainer found for %s', vim.fn.pathshorten(workspace_dir))
    end
    local data = docker.inspect(id, { timeout = config.attach.timeout_ms })
    if not data or not vim.tbl_get(data, 'State', 'Running') then
        return nil, string.format('devcontainer %s is not running', vim.fn.pathshorten(id))
    end
    return make_attach(workspace_dir, data)
end

return M
