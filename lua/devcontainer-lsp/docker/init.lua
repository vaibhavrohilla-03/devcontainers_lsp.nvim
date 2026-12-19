local M = {}

local config = require('devcontainer-lsp.config')
local utils = require('devcontainer-lsp.utils')
local log = require('devcontainer-lsp.log').docker

---@class devcontainer.docker.Inspect: table
---@field Id string
---@field Created string
---@field Path string
---@field Args string[]
---@field State table
---@field Image string
---@field Name string starts with "/"

---@param name_or_id string
---@param opts? { timeout?: integer }
---@return devcontainer.docker.Inspect?
function M.inspect(name_or_id, opts)
    local cmd = utils.flatten(config.docker_cmd, 'inspect', '--format', 'json', name_or_id)
    local ok, result = pcall(function()
        return vim.system(cmd, { text = true }):wait(opts and opts.timeout)
    end)
    if not ok or result.code ~= 0 then
        log.debug('docker inspect failed for %s: %s', name_or_id, ok and result.stderr or result)
        return nil
    end
    local decoded, data = pcall(vim.json.decode, result.stdout)
    if not decoded or type(data) ~= 'table' or type(data[1]) ~= 'table' then
        log.warn('Could not parse docker inspect output for %s', name_or_id)
        return nil
    end
    return data[1]
end

---@param container_name string
---@param abspath string
---@return string
function M.uri_from_container_name(container_name, abspath)
    assert(vim.startswith(abspath, '/'), 'Invalid abspath when constructing docker URI')
    if not vim.startswith(container_name, '/') then
        log.warn('Container name does not start with "/" (adding): %s', container_name)
        container_name = '/' .. container_name
    end
    return string.format('docker:/%s%s', container_name, abspath)
end

local DOCKER_URI_PATTERN = '^docker:/(/[^/]*)(/.*)'

---@param uri string
---@return string? container
---@return string? path
function M.parse_uri(uri)
    local container, path = uri:match(DOCKER_URI_PATTERN)
    return container, path
end

return M
