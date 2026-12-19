local M = {}

---@vararg table
---@return table
function M.flatten(...)
    return vim.iter({ ... }):flatten(math.huge):totable()
end

---@class devcontainer_lsp.LazyToString
---@field args any[]
---@field tostring fun(value, ...): string
local LazyToString = {}

function LazyToString:__tostring()
    return self.tostring(vim.F.unpack_len(self.args))
end

--- Create wrapper that converts a value to string only when __tostring metamethod is invoked
---@param tostring fun(value, ...): string
function M.lazy_tostring(tostring, ...)
    return setmetatable({ tostring = tostring, args = vim.F.pack_len(...) }, LazyToString)
end

--- Create wrapper that calls vim.inspect lazily, only when __tostring metamethod is invoked
---@param value any
---@param opts? vim.inspect.Opts
function M.lazy_inspect(value, opts)
    return M.lazy_tostring(vim.inspect, value, opts)
end

local inspect_oneline = { newline = ' ', indent = '' }

---@param value any
---@param opts? vim.inspect.Opts
function M.lazy_inspect_oneline(value, opts)
    return M.lazy_inspect(value, opts and vim.tbl_extend('error', inspect_oneline, opts) or inspect_oneline)
end

return M
