# AGENTS.md — Developer Guide for AI Agents

## Repository Overview

`hermes-webui-nix` is a **Nix flake** that packages [Hermes WebUI](https://github.com/nesquena/hermes-webui) for NixOS and Home Manager. It bundles the upstream Python web server, wires in the `hermes-agent` runtime via [llm-agents.nix](https://github.com/numtide/llm-agents.nix), and provides systemd user services for the WebUI and Gateway.

```
├── flake.nix                 # Entry point: packages, modules, overlays, apps
├── pkgs/hermes-webui.nix     # Package derivation: fetch, install, wrap
├── modules/nixos.nix         # NixOS module: firewall, lingering
├── modules/home-manager.nix  # Home Manager module: user services, config
├── .github/workflows/        # CI: weekly auto-update with PR
```

No build system beyond `nix build` / `nix flake check`. No tests.

## Tech Stack

- **Language:** Nix (all source files)
- **Framework:** Nix flake + NixOS/Home Manager module system
- **Upstream:** Python web server (not in this repo)
- **CI:** GitHub Actions (weekly `nix-update` + auto PR)

## Key Architecture

1. **Package** (`pkgs/hermes-webui.nix`): Fetches the upstream GitHub release and installs the same runtime tree upstream's own `nix/packages.nix` ships: `api/`, `static/`, `server.py`, `bootstrap.py`, `managed_agent_startup.py`, `startup_memory_limits.py`, `mcp_server.py`, `requirements.txt`, plus a generated `api/_version.py`. Wrapped with Python deps (`pyyaml`, `cryptography`).

2. **Agent package**: `llm-agents`' `hermes-agent`, used as-is (re-exported as `packages.${system}.hermes-agent` so both modules and users pick the same build). llm-agents already relaxes the pins that used to force a local override (`prompt_toolkit`, `markdown`).

3. **NixOS module** (`modules/nixos.nix`): Opens firewall port, enables user lingering.

4. **Home Manager module** (`modules/home-manager.nix`): Defines `hermes-webui` and `hermes-gateway` systemd user services. The start script extracts `HERMES_PYTHON` from the agent's wrapper to reuse its Python environment.

5. **Runtime model:** WebUI extracts `HERMES_PYTHON` from the `hermes` CLI wrapper, then runs `server.py` with that interpreter — sharing the agent's Python environment instead of duplicating it.

## Module Options

### NixOS module (`services.hermes-webui`)
| Option | Type | Default | Notes |
|--------|------|---------|-------|
| `enable` | bool | false | |
| `port` | port | 8787 | Firewall |
| `user` | str | required | Linger target |
| `enableGateway` | bool | true | |
| `agentPackage` | package | from llm-agents | |

### Home Manager module (`services.hermes-webui`)
| Option | Type | Default | Notes |
|--------|------|---------|-------|
| `enable` | bool | false | |
| `host` | str | "0.0.0.0" | Bind address |
| `port` | port | 8787 | |
| `enableGateway` | bool | true | |
| `passwordFile` | nullOr str | null | Runtime path, not store |
| `package` | package | this flake | |
| `agentPackage` | package | from llm-agents | |
| `agentSourceRoot` | nullOr str | null | Agent dir (with `run_agent.py`); derived from `agentPackage` when null |
| `removeStaleDropins` | bool | true | Purge unmanaged `*.service.d/` drop-ins for both units on activation |
| `browser.local.enable` | bool | false | Add nixpkgs chromium + `AGENT_BROWSER_EXECUTABLE_PATH` for tool browser / browser-cdp |
| `browser.local.executable` | nullOr str | null | Override the browser binary (e.g. unfree Google Chrome); skips the chromium dep |

## Flake Outputs

- `packages.${system}.hermes-webui` — the package
- `packages.${system}.hermes-agent` — llm-agents' agent package re-exported for the modules
- `apps.${system}.hermes-webui` — `nix run`
- `nixosModules.default` / `nixosModules.hermes-webui`
- `homeModules.default` / `homeModoles.hermes-webui`
- `overlays.default`

## Common Operations

```bash
# Build
nix build .#hermes-webui

# Run directly
nix run .

# Check syntax
nix flake check

# Update flake inputs
nix flake update

# Bump version manually
nix shell nixpkgs#nix-update -c nix-update --build hermes-webui
```

## Upstream Patch Status

No patches are applied to the WebUI sources any more. The one we carried until
v0.51.653 (approval notify callback had to call `submit_pending`, otherwise every
local approval answered HTTP 409 `gateway_run_unavailable`) is handled upstream
since v0.52: `streaming.py`'s notify callback calls
`settle_gateway_pending_local_notification()`, which binds the plugin-free
"mirror" entry to the parked producer via `_GATEWAY_MIRROR_TOKEN`, and
`_resolve_approval_legacy()` then routes the click through
`resolve_gateway_pending_local()`. Re-adding the old `sed` patch now breaks
approvals instead of fixing them (`_submit_webui_pending` no longer exists).

If an install reports 409 on approval, compare `api/route_approvals.py` against
current upstream before reintroducing a patch.

## Known Pitfall: systemd user drop-ins

The two units this module owns (`hermes-webui`, `hermes-gateway`) are fully declarative: Home Manager regenerates the main unit files with the current store paths on every switch. **However**, systemd merges any file found in `~/.config/systemd/user/<unit>.service.d/` on top of the unit, and neither Home Manager nor NixOS manage that directory. A hand-written drop-in (e.g. one that historically injected `PYTHONPATH=` with old store paths) therefore survives every switch and silently overrides the unit's `Environment=`.

The symptom is a mixed-version crash after an agent bump, e.g.:

```
ImportError: cannot import name 'mkdir_under_hermes_home' from 'hermes_constants'
(/nix/store/<old>-hermes-agent-.../site-packages/hermes_constants.py)
```

(`hermes_logging.py` from the new package imports a helper the old `hermes_constants.py` doesn't have.)

Defences in the module:
- `removeStaleDropins` (default true): an activation step purges `hermes-webui.service.d/` and `hermes-gateway.service.d/` and restarts the units if anything was removed.
- The WebUI start script **re-exports** `PYTHONPATH`, `HERMES_WEBUI_AGENT_DIR` and `HERMES_BUNDLED_PLUGINS` after systemd has applied drop-ins, so the declared values are authoritative even between activations.
- The Gateway start script `unset`s `PYTHONPATH` — the agent resolves its modules via `HERMES_PYTHON_SRC_ROOT`, so a polluted path can never shadow them.

Disable `removeStaleDropins` only if you deliberately add your own drop-ins to these units.

## Local browser tools

The local "tool browser" / `browser-cdp` tools require a Chromium binary. Hermes
discovers one via `AGENT_BROWSER_EXECUTABLE_PATH` → `chromium`/`google-chrome`
on `PATH` → the Playwright cache; without one the tools are hidden. Enable via
`services.hermes-webui.browser.local.enable` (adds nixpkgs `chromium` and sets
`AGENT_BROWSER_EXECUTABLE_PATH` on both units), or point
`browser.local.executable` at an existing browser to avoid the chromium
dependency. Headless mode works, so this is fine on servers/VMs.

The `browser-use` backend is a separate case: by default it runs the
`agent-browser` CLI **locally** — the package this module already installs via
`home.packages` — and only uses a cloud browser when `BROWSER_USE_API_KEY` is
set. It needs no browser binary from `browser.local`, but it does need
`agent-browser` on the service `PATH`.

## Known Pitfall: `HERMES_WEBUI_AGENT_DIR` must name a real directory

llm-agents ships `hermes-agent` as a **wrapper**: the Python sources live in the
separate `hermes-agent-unwrapped` derivation, and `bin/hermes` exports their real
location as `HERMES_PYTHON_SRC_ROOT`. The wrapper contains no
`lib/python3.X/site-packages` at all.

The module must therefore not hardcode
`${agentPackage}/${pkgs.python3.sitePackages}`. A non-blank
`HERMES_WEBUI_AGENT_DIR` always wins over the WebUI's own runtime discovery
(`managed_agent_startup.py`), so a wrong-but-non-empty value suppresses
discovery: the server starts healthy and every chat fails with

```
AIAgent not available -- check that hermes-agent is on sys.path
```

even though `hermes-agent` *is* on `sys.path` as an empty directory. The module
resolves the directory as: option `agentSourceRoot` → existing
`site-packages` in `agentPackage` → `HERMES_PYTHON_SRC_ROOT` parsed from
`agentPackage/bin/hermes` → the conventional path as a last resort.

Verify the exported value with:

```bash
nix eval --json .#nixosConfigurations.<host>.config.home-manager.users.<user>\
.systemd.user.services.hermes-webui.Service.Environment \
  | jq -r '.[] | select(test("AGENT_DIR|PYTHONPATH"))'
```

and that the path contains `run_agent.py`.

## Known Pitfall: the service `PATH` must include the Home Manager profile

Both units set an explicit `PATH=`. Everything this module installs goes through
`home.packages` (the Home Manager profile) — `agent-browser`, `nodejs`,
`ripgrep`, `docker` — so **the profile directory must be first on that `PATH`**,
otherwise those binaries are invisible to the agent.

The failure is confusing on purpose: `browser_exec` returns
`agent-browser CLI not found` and then falls back to
`hermes pm install agent-browser`, which fails with
`pm-runtime: packaged PM runtime is missing` (the Nix derivation ships no PM
runtime). Meanwhile `hermes doctor` cheerfully reports
`✓ agent-browser (/etc/profiles/per-user/<user>/bin/agent-browser)` — because
doctor runs in the interactive shell, whose `PATH` does contain the profile.

`servicePath` therefore starts with `${config.home.profileDirectory}/bin`, which
resolves correctly however Home Manager is installed (system-wide submodule,
`nix.useXdg`, or standalone). To confirm the services can see a binary:

```bash
tr '\0' '\n' < /proc/$(pgrep -f 'gateway run' | head -1)/environ \
  | grep '^PATH=' | cut -c6- | tr ':' '\n'
```


## Notes for Maintainers

- The `flake.lock` pins `llm-agents.nix` — version bumps of `hermes-webui` don't affect the agent version.
- There is deliberately no local `hermes-agent` override any more: llm-agents' own `pythonRelaxDeps` covers the `==` pins that nixpkgs bumped. If a future agent release reintroduces a pin nixpkgs breaks, add the override back as a small `overridePythonAttrs` helper rather than a forked package file.
- When bumping `hermes-webui`, diff the upstream release's top-level files against `installPhase`: new Python entry points (like `managed_agent_startup.py` in v0.52) must be installed or the server fails to import.
- `passwordFile` is read at runtime (shell `cat` in the start script), keeping secrets out of the Nix store.
- The start script's `HERMES_PYTHON` extraction (`grep -oP "HERMES_PYTHON='\K[^']+"`) depends on the `hermes` wrapper's internal format — fragile if the upstream agent changes its wrapper.
- Supporting `x86_64-linux` and `aarch64-linux` only.
