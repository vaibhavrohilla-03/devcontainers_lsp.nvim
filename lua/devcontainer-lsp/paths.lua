local M = {}

local config = require('devcontainer-lsp.config')
local utils = require('devcontainer-lsp.utils')
local rpc = require('devcontainer-lsp.lsp.rpc')
local log = require('devcontainer-lsp.log').paths
local docker = require('devcontainer-lsp.docker')

local augroup = vim.api.nvim_create_augroup('devcontainer-lsp.paths', { clear = true })

local URI_SCHEME_PATTERN = '^([a-zA-Z]+[a-zA-Z0-9.+-]*):.*'

---@param item devcontainer_lsp.LspTypeIter.Item
local function item_is_uri(item)
    return item.kind == 'base' and (item.name == 'URI' or item.name == 'DocumentUri')
end

local lsp_uri_mappings = rpc.make_mappings(item_is_uri)

---@param ctx devcontainer_lsp.rpc.MappingContext
local function context_to_string(ctx)
    return string.format('%s:%s:%s: %s', ctx.method, ctx.direction, ctx.type, ctx.tree)
end

local context_to_string_mt = { __tostring = context_to_string }

---@type devcontainer_lsp.rpc.MappingFn
---@param map_fn fun(path: string): string? must return an URI or nil, use vim.uri_encode and (vim.uri_from_fname or vim.uri_encode)
---@param ctx devcontainer_lsp.rpc.MappingContext
---@param value any
local function map_uri(map_fn, ctx, value)
    local mt = getmetatable(ctx)
    assert(mt == nil or mt == context_to_string_mt) -- currently we assume these are temporary tables
    setmetatable(ctx, context_to_string_mt)

    if type(value) ~= 'string' or not value:match(URI_SCHEME_PATTERN) then
        log.error('%s : not an URI: %s', ctx, vim.inspect(value))
        return
    end
    ---@cast value string

    local new_value = map_fn(value)

    if new_value then
        if log:level_enabled(log.levels.trace) then
            log.trace('%s : map uri: "%s" => "%s"', ctx, value, new_value)
        else
            log.debug('map uri: "%s" => "%s"', value, new_value)
        end
        value = new_value
    end

    return value
end

--- Is there anything that can open docker:// buffers (netman.nvim or similar)?
---@type boolean?
local docker_handler_ok

---@return boolean
local function docker_handler_available()
    if docker_handler_ok == nil then
        docker_handler_ok = next(vim.api.nvim_get_autocmds { event = 'BufReadCmd', pattern = 'docker://*' }) ~= nil
            or (not package.loaded['netman'] and pcall(require, 'netman'))
        docker_handler_ok = not not docker_handler_ok
    end
    return docker_handler_ok
end

---@type boolean
local warned_no_docker_handler = false

--- Match `path` against `from` and return the length of the matched prefix.
---@param from string
---@param path string
---@param boundary_aware boolean
---@return integer? prefix_end
local function match_prefix(from, path, boundary_aware)
    from = from:gsub('/+$', '')
    if from == '' then
        from = '/'
    end

    if not boundary_aware then
        local _, end_ = path:find(from, 1, true)
        return end_
    end

    if path == from then
        return #from
    elseif from == '/' then
        return 0
    elseif path:sub(1, #from + 1) == from .. '/' then
        return #from
    end
end

---@param attach devcontainer_lsp.Attach
---@return table<string, fun(path: string): string?>
function M.make_mappers(attach)
    local workspace_dir = vim.fs.normalize(attach.workspace_dir)
    local remote_dir = vim.fs.normalize(attach.remote_dir)
    local boundary_aware = config.mapping.boundary_aware ~= false

    ---@type devcontainer_lsp.rpc.PerDirection<{ [1]: string, [2]: string }[]>
    local path_mappings = {
        server2client = {
            { remote_dir, workspace_dir },
        },
        client2server = {
            { workspace_dir, remote_dir },
        },
    }

    ---@type table<string, fun(path: string): string?>
    local mappers = {}

    for dir, dir_mappings in pairs(path_mappings) do
        mappers[dir] = function(uri)
            local scheme = uri:match(URI_SCHEME_PATTERN)
            if not scheme then
                log.trace('Not a URI: %s', uri)
                return
            end

            if scheme == 'file' then
                local path = vim.uri_to_fname(uri)
                for _, mapping in ipairs(dir_mappings) do
                    local from, to = mapping[1], mapping[2]
                    local end_ = match_prefix(from, path, boundary_aware)
                    if end_ then
                        return vim.uri_from_fname(to .. path:sub(end_ + 1))
                    end
                end

                if dir == 'client2server' then
                    -- Host paths outside the workspace are usually valid in both namespaces.
                    log.debug('Path outside workspace sent to server, keeping: %s', path)
                else -- server2client
                    local policy = config.mapping.outside_workspace
                    if policy == 'host' and vim.uv.fs_stat(path) then
                        return -- the same file exists on the host, keep it
                    end
                    if policy ~= 'keep' then
                        if docker_handler_available() then
                            return docker.uri_from_container_name(attach.container_name, vim.fs.abspath(path))
                        elseif not warned_no_docker_handler then
                            warned_no_docker_handler = true
                            log.notify.warn(
                                'No handler for "docker://" buffers, keeping container path as-is (install netman.nvim or set mapping.outside_workspace = "keep")'
                            )
                        end
                    end
                end
            elseif scheme == 'docker' then
                if dir == 'server2client' then
                    -- We don't expect docker:// paths from within a docker container
                    log.warn('Server sent URI with "docker" scheme: %s', uri)
                else -- client2server
                    -- Sending docker:// buffer to the server - translate to the in-container path
                    local container, path = docker.parse_uri(uri)
                    container = container and container:gsub('^/', '')
                    if not container then
                        log.warn('Could not parse docker URI: %s', uri)
                    elseif container ~= attach.container_name then
                        log.warn('Sending docker path with container "%s" to server in container "%s"', container, attach.container_name)
                    else
                        return vim.uri_from_fname(assert(path))
                    end
                end
            else
                log.trace('Unsupported scheme: %s', uri)
            end
        end
    end

    return mappers
end

---@param config vim.lsp.ClientConfig
---@param workspace_dir string
---@return vim.lsp.Client?
local function get_lsp_client_by_config(config, workspace_dir)
    local clients = {}
    for _, client in ipairs(vim.lsp.get_clients { name = config.name }) do
        if client.config == config then
            table.insert(clients, client)
        end
    end

    if #clients == 0 then
        log.warn('Could not find %s LSP client for "%s"', config.name, workspace_dir)
    elseif #clients > 1 then
        log.warn('More than one %s LSP client for "%s"', config.name, workspace_dir)
    end

    return clients[1]
end

---@param config vim.lsp.ClientConfig
---@param cmd string[]
---@param attach devcontainer_lsp.Attach
---@return fun(dispatchers: vim.lsp.rpc.Dispatchers): vim.lsp.rpc.PublicClient
function M.setup(config, cmd, attach)
    local mappers = M.make_mappers(attach)
    local rpc_client = rpc.wrap_cmd(config, cmd, lsp_uri_mappings, function(ctx, value)
        local mapper = mappers[ctx.direction]
        if not mapper then
            log.exception('Invalid direction: %s', ctx.direction)
        end
        return map_uri(mapper, ctx, value)
    end)

    if docker_handler_available() then
        vim.api.nvim_create_autocmd('BufAdd', {
            desc = 'Attach LSP client to docker:// buffer',
            group = augroup,
            pattern = string.format('docker://%s*', attach.container_name),
            callback = function(o)
                local client = get_lsp_client_by_config(config, attach.workspace_dir)
                if client then
                    log.debug('Attaching client %s (%s) to buffer %s', client.id, client.config.name, o.buf)
                    vim.lsp.buf_attach_client(o.buf, client.id)
                end
            end,
        })
    end

    return rpc_client
end

return M
