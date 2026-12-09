# 📦 devcontainers.nvim

**This is a fork and a revamp version of the original repository suited to personal use**



Neovim plugin that runs LSP servers inside an already-running [devcontainer](https://containers.dev) while Neovim stays on the host, translating file paths in both directions of the LSP RPC stream.

This is an attach-only fork: it **never starts, stops, creates or removes containers**. If a matching container is not running, the LSP server simply runs locally (or not at all, depending on your setup).

## ✨ Features

- [x] Run the LSP server in a running devcontainer while Neovim runs on the host
- [x] Translate paths within the LSP `root_dir` between container and host paths
- [x] Translate paths outside of `root_dir`, so `textDocument/definition` into container system files works
- [x] Attach only when `.devcontainer/` exists in `root_dir` and a matching container is running
- [x] Leave the LSP configuration byte-for-byte untouched when not attaching
- [x] Compatible with the `vim.lsp.config` API and the legacy nvim-lspconfig `on_new_config` API
- [x] No `devcontainer` CLI required (only `docker`)

## 📝 Design

VSCode starts a headless instance of itself inside the container and connects a frontend to it. This plugin takes a different approach: Neovim runs on the host with your full configuration, and only the LSP server is executed inside the container with `docker exec`. devcontainers.nvim intercepts the RPC communication between the LSP client and server and rewrites every URI so each side sees paths from its own namespace.

```mermaid
flowchart LR
    subgraph Neovim
        client["LSP Client"] <-- RPC --> mapping["Path mapping"]
    end
    mapping <-- RPC --> server["LSP server"]
    subgraph Devcontainer
        server <--> containerFs["Container files"]
    end
```

URIs are located precisely using the [metaModel.json](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#metaModel) from the LSP specification instead of regex-scanning every string.

## ⚙️ Configuration

Requirements:

- Neovim 0.11+
- Docker (the daemon must be reachable)
- A running devcontainer for the workspace (started however you normally start it, e.g. VS Code or the devcontainer CLI)
- Linux host (path semantics assume `/`-separated absolute paths)

```lua
{
    'jedrzejboczar/devcontainers.nvim',
    dependencies = {
        'netman.nvim', -- optional: browse files inside the container
    },
    opts = {},
}
```

For all options see [devcontainers/config.lua](lua/devcontainers/config.lua). The defaults are:

```lua
require('devcontainers').setup {
    log = { level = 'warn' },
    docker_cmd = 'docker',
    attach = {
        enabled = true,
        start = false,          -- must stay false: this plugin never starts containers
        exec = 'docker',        -- 'docker' | 'devcontainer'
        container = nil,        -- string | fun(workspace_dir): string?
        user = nil,             -- string | fun(attach): string?
        remote_dir = nil,       -- string | fun(attach): string?
        timeout_ms = 2000,      -- per docker command
        probe_server = true,    -- run `<server> --help` once in the container
    },
    mapping = {
        outside_workspace = 'docker', -- 'docker' | 'host' | 'keep'
        boundary_aware = true,
    },
}
```

`attach.start = true` is an error; there is no container lifecycle code in this fork.

**Optional dependencies:**

- [netman.nvim](https://github.com/miversen33/netman.nvim) (or another plugin) providing `BufReadCmd` for `docker://` buffers, needed to open files that exist only inside the container
- [overseer.nvim](https://github.com/stevearc/overseer.nvim) is no longer used

## 🚀 Getting started (`vim.lsp.config`)

```lua
vim.lsp.config('clangd', { cmd = require('devcontainers').lsp_cmd({ 'clangd' }) })
```

Or wrap an existing `cmd`:

```lua
vim.lsp.config('clangd', { cmd = require('devcontainers').lsp_cmd(vim.lsp.config.clangd.cmd) })
```

You can use a different `cmd` per directory with `require('devcontainers.local_cmd').set(root_dir, client_name, cmd)`, optionally from an [exrc](https://neovim.io/doc/user/options.html#'exrc') `.nvim.lua`:

```lua
require('devcontainers.local_cmd').set('/some/dir', 'clangd', { 'clangd', '--query-driver=/usr/bin/arm-none-eabi-*' })
```

### nvim-lspconfig + on_new_config

> Legacy API, still supported.

```lua
local lspconfig_util = require('lspconfig.util')
lspconfig_util.on_setup = lspconfig_util.add_hook_after(lspconfig_util.on_setup, function(config, user_config)
    config.on_new_config = lspconfig_util.add_hook_after(config.on_new_config, require('devcontainers').on_new_config)
end)
```

Or for a single client:

```lua
require('lspconfig').clangd.setup {
    cmd = { 'clangd', '--background-index', '--clang-tidy' },
    on_new_config = require('devcontainers').on_new_config,
}
```

### How a container is found

1. `attach.container` (string or function)
2. `devcontainer.local_folder` label on a running container
3. container named after the workspace directory
4. running container with a mount covering the workspace

The workspace path inside the container comes from the container's mounts (longest matching source), then `devcontainer.metadata` (`workspaceFolder`), then `attach.remote_dir`. The user is `attach.user`, then metadata `remoteUser`, then `Config.User`.

## 🛠️ Commands

- `DevcontainersExec cmd...` - run a command in the resolved container
- `DevcontainersInfo` - show the resolved container, user and path mappings
- `DevcontainersLog` - open the plugin log

## 🧹 Lifecycle

The LSP server is a normal child of `docker exec`, which is a child of Neovim. Quitting Neovim shuts the server down; the container keeps running. The plugin never sets `detached`, never starts a daemon and never runs `docker stop`/`devcontainer down`.
