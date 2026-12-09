# Revamp plan: attach-only, translation-focused `devcontainers.nvim` fork

Baseline I read: upstream `master` @ `2def3fc` (`lsp/rpc.lua`, `paths.lua`, `init.lua`, `manager.lua`, `cli.lua`, `cache.lua`, `docker/*`, `config.lua`, `plugin/devcontainers.lua`). Your fork may differ; rebase or diff first.

## 0. Goals and non-goals

**Goals**

- G1: Never start, stop, create or remove a container. `nvim` attaches to an already-running devcontainer or does nothing.
- G2: Never run the `devcontainer` CLI during normal editing. Use `docker` only (configurable via existing `docker_cmd`).
- G3: Keep the verified LSP URI translation (`lsp/rpc.lua` + `lsp/operation_tree.lua` + `lsp/meta_model.lua`).
- G4: Trigger only when the LSP `root_dir` contains `.devcontainer/` and a matching container is running and has the workspace mounted.
- G5: Leave the LSP config byte-for-byte untouched when not attaching: same `cmd`, `cwd`, `env`, capabilities, handlers, root_dir.
- G6: When `nvim` exits, the LSP server exits; the container keeps running. No detached daemons.

**Non-goals**

- Starting/building containers (`DevcontainersUp` disappears).
- Managing container lifecycle, logs, or ports.
- Replacing the `devcontainer` CLI for `exec` (unless you opt in).
- Windows/macOS host support (Linux path semantics assumed; note it in docs).

## 1. Normative behavior

For a client start with `config.name`, `config.root_dir = R`, base command `C`:

1. If `R` is nil or `R/.devcontainer` does not exist → fallback to `C` unchanged.
2. Resolve a running container `K` for `R` (section 3). If none → fallback.
3. Resolve `remote_dir D`, `remote_user U` for `K`. If the workspace mount can't be determined → fallback with one warning.
4. Build `C' = docker exec -i [-u U] -w D K <C...>`.
5. Return the RPC client for `C'` with URI mapping `R <-> D` and `docker://` fallback policy.
6. No `devcontainer up`, no `read-configuration`, no `docker events`, no `docker start`.

Fallback means literally `require('devcontainers.lsp.rpc').cmd_to_rpc(config, C)(dispatchers)` - the same code path `nvim` would use without the plugin.

| Scenario | Result |
|---|---|
| `.devcontainer` + running container + mount | attach, translate |
| `.devcontainer` + stopped/exited container | fallback, one warning, no start |
| `.devcontainer` + no container | fallback, one warning |
| no `.devcontainer` | fallback, silent |
| docker daemon down / timeout | fallback, one warning |
| container running, `clangd` missing | fallback (optional preflight) or LSP error |
| nvim quits | clangd exits, container stays |

## 2. Config schema

Keep old keys working, add new ones with these defaults:

```lua
require('devcontainers').setup({
  -- existing
  log = { level = 'warn' },
  lsp_version = '3.17',
  docker_cmd = 'docker',
  devcontainers_cli_cmd = 'devcontainer', -- kept only for exec backend = 'devcontainer'
  lsp_extensions_filter = nil,

  attach = {
    enabled = true,
    start = false,            -- hard default: never start
    exec = 'docker',          -- 'docker' | 'devcontainer'
    container = nil,          -- string | fun(workspace_dir): string?
    user = nil,               -- string | fun(attach): string?
    remote_dir = nil,         -- string | fun(attach): string?
    timeout_ms = 2000,        -- per docker command
    probe_server = true,      -- run `<server> --help` once in container
  },
  mapping = {
    outside_workspace = 'docker', -- 'docker' | 'host' | 'keep'
    boundary_aware = true,
  },
})
```

Deprecations: if `attach.start == true`, warn and keep old `up` code behind that flag, or refuse with a clear message. My recommendation: remove the code and make `start = true` an error, so the fork can't accidentally regain lifecycle behavior.

## 3. Container resolution (`attach.lua`, new)

```lua
---@class devcontainers.Attach
---@field workspace_dir string   -- host path, normalized and realpath-resolved
---@field container_id string
---@field container_name string -- docker Name, leading '/' stripped or kept consistently
---@field remote_dir string
---@field remote_user? string
---@field config_path? string
```

```lua
---@param workspace_dir string
---@param client_name string
---@return devcontainers.Attach|nil, string? reason
function M.resolve(workspace_dir, client_name)
```

**Step 3.1 - find candidate containers**, first match wins:

1. Explicit `config.attach.container` (string or function).
2. Label lookup: `docker ps --filter status=running --filter label=devcontainer.local_folder=<workspace_dir> --format '{{.ID}}'`.
3. Name convention: `docker ps --filter status=running --filter name=^/<basename(workspace_dir)>$ --format '{{.ID}}'`.
4. Mount scan (last resort, slower): `docker ps -q --filter status=running`, then inspect each and keep ones whose `Mounts[].Source` matches `workspace_dir`.

If several ids match in one step: prefer the one whose inspect `Name` equals the configured name; otherwise sort by `Created` descending and warn. Never pick a non-running container.

**Step 3.2 - one inspect call** per candidate:

```bash
docker inspect <id>            # JSON array, decode [1]
```

Extract:

- `State.Running` (re-check; container may have died between `ps` and `inspect`).
- `Name` (strip leading `/` for display, keep normal form for `docker://` URIs).
- `Mounts` → `{ Source, Destination, Type }`.
- `Config.Labels['devcontainer.metadata']` → JSON array of objects; merge in order. Fields of interest: `remoteUser`, `workspaceFolder`, `containerUser`.
- `Config.User` fallback.

**Step 3.3 - map host workspace to container path:**

For each mount, normalize `Source` (`vim.fs.normalize`, plus `vim.uv.fs_realpath` when both sides exist) and compare against `workspace_dir` normalized/realpath-resolved.

- Exact source match → `remote_dir = Destination`.
- Otherwise, if mount source is an ancestor of `workspace_dir` → `remote_dir = Destination .. workspace_dir:sub(#source + 1)`.
- Choose the longest matching source; warn if several equally long.
- If no mount matches, use metadata `workspaceFolder` only if it is a plausible absolute path, else fail.

**Step 3.4 - remote user precedence:** `config.attach.user` → metadata `remoteUser` (last non-nil in array) → `Config.User` → nil (omit `-u`).

Normalization is important for your `/mnt/storage/...` paths: Docker records the source as given at creation time; compare both raw-normalized and realpath forms.

## 4. Exec backend (`exec.lua`, new)

```lua
---@param attach devcontainers.Attach
---@param server_cmd string[]
---@return string[]
function M.cmd(attach, server_cmd)
  -- { 'docker', 'exec', '-i', '-u', U, '-w', D, K, unpack(server_cmd) }
end
```

Rules:

- Always argv list, never a shell string (paths with spaces are safe).
- `-i` always, `-t` never.
- Omit `-u` when user is nil.
- Do not pass host `cmd_env`/`cmd_cwd`; `-w` sets the container workdir. Document this difference.
- `server_cmd[1]`: for container execution use the command name (`clangd`), not the host `exepath`. Keep the original table for local fallback; never mutate it (upstream mutates `config.cmd[1]`).
- Optional preflight: `docker exec <K> <server_cmd[1]> --help` with a 2 s timeout, once per root; on failure fall back. This mirrors upstream's test but without the devcontainer CLI.
- Never set `detached = true`.

If `attach.exec == 'devcontainer'`, keep the old `devcontainer exec --workspace-folder` path as an explicit opt-in, but it still must not call `up`.

## 5. LSP wiring (`init.lua`)

Replace the coroutine + stub flow: container resolution is synchronous `docker inspect` and fast, so no stub is needed.

```lua
function M.lsp_cmd(cmd, opts)
  opts = opts or {}
  return function(dispatchers, config)
    local root = config.root_dir
    local base_cmd = resolve_local_cmd(cmd, config)   -- existing local_cmd logic
    local attach, reason = attach_mod.resolve(root, config.name)
    if not attach then
      maybe_warn(reason, root)
      return rpc.cmd_to_rpc(config, base_cmd)(dispatchers)
    end
    local final_cmd = exec_mod.cmd(attach, base_cmd)
    return paths.setup(config, final_cmd, attach)(dispatchers)
  end
end
```

- Keep the function form of `cmd`; `vim.lsp.config` supports it.
- Do not set or mutate `config._devcontainers`, `config.cmd`, `config.cmd_cwd`, `config.detached`.
- Keep `opts.before_start(config, attach)` for compatibility, called before spawn.
- Map `opts.no_local_fallback` to "return nil/error instead of local" only if you still want it.
- Legacy `on_new_config(config, root_dir)`: same gating; it must not call `ensure_up`.

Warn-once: keep a `table<root, true>` so a stopped container doesn't spam messages on every LSP restart.

## 6. Path translation (`paths.lua`)

Refactor `setup(config, cmd, workspace_dir)` to `setup(config, cmd, attach)`; delete `cache.get`.

Changes:

1. Mappers from `attach.remote_dir`/`attach.workspace_dir`.
2. **Boundary-aware matching** (new): map when `path == from` or `path:sub(1, #from + 1) == from .. '/'`, not on a bare prefix (`/repo` must not match `/repo2`).
3. Longest-prefix ordering if more than one mapping is ever added.
4. `server2client` outside the workspace, configurable:
   - `host`: keep the path if `vim.uv.fs_stat(path)` exists on the host (e.g. a mujoco header mounted on both sides).
   - `docker`: convert to `docker://<container><path>` only if a `docker://` buffer handler exists (netman or a registered `BufReadCmd`); otherwise keep and warn once.
   - `keep`: leave as-is.
5. `client2server` outside the workspace: `docker://` URIs are parsed and translated as today; plain host paths are left unchanged (they are usually system paths valid in both namespaces).
6. Attach the `docker://` `BufAdd` autocmd only when a handler exists.
7. Keep `initialize.processId = vim.NIL` (needed for pyright, harmless for clangd).
8. Do not change `lsp/rpc.lua`, `operation_tree.lua`, or `meta_model.lua` in this phase. They are the correct core.

## 7. Dead code removal

After the new path is green:

- `manager.lua`: delete `ensure_up`; keep `is_workspace_dir`/`find_workspace_dir` only as shims (and fix `find_workspace_dir` ignoring its `dir` argument) or move them to `attach.lua`.
- `cli.lua`: delete `devcontainer_up`, `read_configuration`, `exec`, `container_is_running`, overseer code, `register_cmd_override` (unless kept for the opt-in exec backend).
- `cache.lua`: delete. Its require alone starts a `docker events` subprocess, so removing it is a real coupling win.
- `docker/events.lua`: delete.
- `docker/init.lua`: drop `M.events`; keep `inspect`, `uri_from_container_name`, `parse_uri`.
- `plugin/devcontainers.lua`: remove `DevcontainersUp`; rewrite `DevcontainersExec` as `docker exec` (or delete); keep the `docker://` buffer handling, and optionally add `DevcontainersInfo` printing the resolved `Attach`.
- `config.lua`: new schema; remove lifecycle keys or make them error.
- `README.md`: rewrite the "automatically start" feature bullet; document attach-only mode, no `devcontainer` CLI requirement, and the `.clangd` integration.

Invariant test (grep-based): the source must contain no `'up'`, `'start'`, `'stop'`, `'down'` invocations of the devcontainer/docker CLIs outside the opt-in backend. Write it as a spec so regressions fail CI.

## 8. Lifecycle and cleanup

- The `docker exec` client is a normal child of `nvim`. On `:qa`, `nvim` sends LSP `shutdown`/`exit`, then closes the RPC pipe; clangd sees EOF and exits.
- Never set `detached = true`, never start a daemon, never run `docker stop`/`devcontainer down`.
- `on_exit` only logs; no container action.
- If `nvim` is SIGKILLed, verify clangd exits when stdin closes. Manual test; if it lingers, document it and optionally add an `on_exit`/`VimLeavePre` that runs `docker exec <K> pkill -f 'clangd.*<remote_dir>'` only for processes we started. Prefer not to add this unless the test fails.
- The clangd index cache lives in the container user's `~/.cache/clangd`; it outlives nvim and survives container restarts but not rebuilds. Mount a cache volume if you want persistence (project-side, not plugin-side).

## 9. Testing

**Unit (busted, like `test/meta_model_spec.lua`)**

- `attach` mount mapping: exact, nested workspace, multiple mounts, no mount, symlinked source, trailing slashes.
- User precedence: config > metadata > Config.User > nil.
- Container discovery precedence and multiple-match ordering (stub `vim.system`/docker output).
- Path mapping: path equal to root, child path, sibling with common prefix (`/repo` vs `/repo2`), trailing slash, non-`file` schemes, outside-workspace policies, `docker://` round trip.
- Fallback identity: with no `.devcontainer`, assert the returned command table equals the input table (no mutation).
- No-lifecycle invariant: fake docker output and assert no `devcontainer` command was requested.

**Manual integration matrix (pnp_simulation)**

1. Container running, repo mounted at `/home/workspace`: diagnostics, goto definition, rename, code action; `:LspInfo` shows one clangd.
2. Container stopped: no `docker start`/`devcontainer up` (watch `docker events --filter event=start` in a terminal), local fallback.
3. No `.devcontainer` repo: identical to no plugin.
4. Container recreated with a different id: LSP restarted manually (`:LspRestart`) picks up the new id.
5. Header outside workspace (`/opt/mujoco/include`): definition opens or warns per policy.
6. Quit nvim: `docker exec <K> pgrep -a clangd` empty; `docker ps` still shows the container Up.
7. `kill -9 nvim`: same check.
8. Rename/format through LSP: files in the bind mount change on the host.
9. `devcontainer` binary removed from `PATH`: everything still works.

**Acceptance criteria**

- No `devcontainer` process spawned during a full edit session (`pgrep -a devcontainer` while nvim runs).
- No container state change (`docker inspect -f '{{.State.StartedAt}}'` unchanged across the session).
- Zero plugin-side changes to a non-devcontainer LSP config.
- Translation works in both directions (client→server URIs and server→client results).

## 10. Phases

**Phase 0 - baseline (half day).** Rebase the fork on upstream, tag it, add a busted harness if absent, record the manual matrix results with the current plugin so regressions are visible.

**Phase 1 - attach resolver + exec (1-2 days).** Add `attach.lua`, `exec.lua`, unit tests. No wiring yet. Acceptance: specs pass with stubbed docker.

**Phase 2 - rewire (1 day).** Change `lsp_cmd` to gate on `attach`; refactor `paths.setup`; keep old modules present but unused. Acceptance: manual matrix 1, 2, 3, 6, 9 pass.

**Phase 3 - delete lifecycle (half day).** Remove `manager.ensure_up`, `cli` lifecycle functions, `cache`, `docker/events`, `DevcontainersUp`; update commands. Acceptance: grep invariant and full matrix pass.

**Phase 4 - polish (half day).** Docs, `:checkhealth devcontainers` (optional: report `.devcontainer`, container id, user, mappings, clangd presence), warn-once messages, deprecation notes.

**Phase 5 - optional.** Upstream the `attach_only` idea as a PR, or keep the fork documented as such.

## 11. Risks and open decisions

- **Labels are not guaranteed.** VS Code and the devcontainer CLI set `devcontainer.local_folder`, but plain `docker run` won't. The name and mount-scan fallbacks cover it; document precedence.
- **Symlinked workspace paths** (`/mnt/storage` may be a symlink): normalize and realpath both sides.
- **Blocking docker calls** inside `cmd`: cap each with `timeout_ms`; on timeout fall back.
- **`docker inspect` JSON shape**: parse defensively (missing `Mounts`, `Labels`, `Name`).
- **Multiple containers**: define deterministic selection (recommend: explicit config > label > name > mount scan, then newest running).
- **Outside-workspace URIs**: docker:// needs netman; default policy is a decision you should make consciously.
- **clangd cache ownership**: if `-u` is omitted, clangd runs as the container default user (often root). Prefer resolving `remoteUser`; document the fallback.
- **Upstream drift**: the more of `lsp/` you leave untouched, the cheaper future merges are.
- **nvim version**: 0.11+ only (uses `vim.lsp.config` and the function form of `cmd`).

Rough total: 3-5 focused days, with the attach resolver and the manual matrix as the real effort. The translation core is already the good part; this revamp mostly deletes lifecycle code and replaces the cache with a single `docker inspect`.
