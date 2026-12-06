# roblox-devflow

Keeps a Roblox/Rojo project's local copies current and runs isolated, source-verified
Studio previews of task worktrees. Windows only. One `devflow.json` per repository
holds everything project-specific; the tool itself is shared.

- **Freshness check** (`devflow check`): is this checkout behind `origin/main`, are the
  mirror checkouts current, which checkout each local Rojo server serves, are preview
  baselines current, is the scheduled update installed. Exit code 2 means STALE.
- **Mirrors**: checkouts that only follow main (for example the original clone and a
  `dev/local` worktree that long-running Rojo servers serve). A scheduled task
  fast-forwards them every few minutes when nothing in them is pending, keeps one
  appended local-only section of `AGENTS.md`, and reruns dependency setup when its
  manifests change. Connected Studio windows receive the new code through Rojo.
  If the original clone is left on a detached HEAD (someone checked out a commit
  there), the update switches it back to main when it is clean and nothing on it
  or on local main is missing from origin/main; otherwise `check` says why.
- **Preview baselines**: local `.rbxl` copies of each place's asset source (normally
  production), downloaded with Open Cloud when the published version changes.
  Art, maps and settings come from these; code always comes from the worktree.
- **Previews** (`devflow preview start`): throwaway local Studio copies of the
  baselines, each with its own Rojo server, session id and connector-reviewed initial
  sync. A verifier compares editor source with a fresh Rojo build before every Play.
  Nothing is published and the copies are never saved.

## Install

Setup is split so an agent can do almost all of it. Only the first two steps need
the user, because they involve the user's own accounts.

**User (once per machine):**

1. GitHub access to this private repository, and a token with read access for Rokit
   (a fine-grained token limited to this repository, Contents: read). Run it yourself:
   `rokit authenticate github --token <token>`. Do not give the token to an agent.
2. An Open Cloud key (below). The agent starts `devflow key set`, which opens a
   prompt window on your screen; paste the key there, never into chat.

**Agent (from a checkout of the project):**

1. Install [Rokit](https://github.com/rojo-rbx/rokit) 1.x if missing, then
   `rokit trust gavinlorenzo/roblox-devflow` and
   `rokit add --global gavinlorenzo/roblox-devflow`. If that reports no release or a
   GitHub error, user step 1 is missing. Update later with `rokit update --global`.
2. `devflow setup`. It is idempotent: it trusts and installs the project's pinned
   tools, installs dependencies, adds the Rojo preview bridge (backing up the plugin),
   restarts mirror Rojo servers, installs the scheduled update and refreshes baselines
   when a key exists. It ends with "Needs attention (agent)" items to fix and
   "Needs the user" items to relay. Add `--mirror <directory>` to create the
   serve-branch mirror on a machine that should run the long-running Rojo servers.
3. Relay the user steps, start `devflow key set` when the user is ready, then rerun
   `devflow setup` until only the Studio connector note remains, and `devflow check`.

The Roblox Studio MCP connector (for agent-driven previews) is installed in Studio
and the agent client by the user; Studio windows opened before a plugin update need
a restart.

### Open Cloud key

Creator Hub -> Open Cloud -> **API Keys** (labelled "API Extensions" in some layouts)
-> Create API Key:

- Access permissions: **legacy-asset** -> **manage**. Nothing else is needed.
- Restrict by experience: off. Restrict IP addresses: off. Expiration: none
  (Roblox expires keys unused for 60 days; the scheduled update keeps it in use).
- The key acts as you: you need edit access to every asset-source place. For
  group-owned places, ask the group owner for a role with place edit access.

The key is stored DPAPI-encrypted for the Windows user under `%LOCALAPPDATA%\devflow`.
`DEVFLOW_OPENCLOUD_KEY` overrides the stored key (for CI or one-off use).

Asset delivery (`legacy-asset`) is currently the only API-key route to a place file;
the `asset` scopes return metadata only. If downloads stop working (key problems
aside), the fallback needs no API: open the asset-source place in Studio, use
**File > Save to File As** (`.rbxl`), then run
`devflow baselines import <Place> <file.rbxl>`. The copy is recorded against the
current publish, so `check` reports it stale again after the next publish.

## devflow.json

```json
{
  "name": "mygame",
  "repository": {
    "origins": ["git@github.com:me/mygame.git"],
    "mainBranch": "main",
    "mirrorBranches": ["main", "dev/local"],
    "serveBranch": "dev/local",
    "localSectionFile": "AGENTS.md"
  },
  "places": [
    { "name": "Lobby", "project": "Lobby/default.project.json", "servePort": 34872,
      "assetSource": 123, "previewPlace": 456 }
  ],
  "preview": {
    "universe": 789,
    "gameSessionAttribute": "MyGamePreviewSession",
    "requiredPaths": ["Packages"],
    "requiredContent": [{ "file": "src/Shared/Env.luau", "contains": "function Env.Namespace(" }]
  },
  "dependencies": {
    "manifests": ["wally.toml", "wally.lock", "aftman.toml"],
    "setup": ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "setup.ps1"]
  }
}
```

| Field | Meaning |
| --- | --- |
| `name` | Folder and scheduled-task name (`devflow <name>`). |
| `repository.origins` | Accepted `origin` URLs; anything else is refused for previews. |
| `mirrorBranches` | Branches whose checkouts are mirrors. Never edit in them. |
| `serveBranch` | Mirror the `servePort` Rojo servers serve (default: last mirror branch). |
| `localSectionFile` | File a mirror may carry one appended local-only section in (`false` for none). |
| `places[].project` | Rojo project, relative to the repository root. |
| `places[].servePort` | Port of that place's long-running mirror Rojo server. |
| `places[].assetSource` | Place whose published version previews start from (usually production). |
| `places[].previewPlace` | Place id previews pretend to be, inside `preview.universe`. Use a place you own, never production, so preview DataStores stay separate. |
| `preview.gameSessionAttribute` | Workspace attribute set to the session id; the game should namespace its Studio DataStores by it. |
| `preview.requiredPaths` / `requiredContent` | Worktree preconditions checked before a preview starts. |
| `preview.verifyServices` | Services whose scripts the verifier compares (defaults to the six code services). |
| `dependencies` | Setup command rerun in a mirror when one of `manifests` changes. |

The scheduled task runs `devflow update --config <machine copy>`; the copy (refreshed
by `devflow install`/`setup`) is used only while a mirror's commit predates its
`devflow.json`, so a project can adopt devflow before the change reaches main.

## Previews (agent workflow)

```
devflow preview start --places Lobby,Rally      # from the task worktree
```

1. For each window, find it with the connector's `list_roblox_studios` (name
   `<name>-<Place>-<session>.rbxl`), read `workspace.DevflowPatch`, review removals and
   anything `UpdatedOutsideSource`, then set `workspace.DevflowApprove` to its `Token`.
2. Before every Play, run `devflow preview preflight`'s script in that window's Edit
   model. Play only if it succeeds; Server/Client `DevflowPlayDigest` must equal its digest.
3. Edits autosync in Edit; Play is a frozen snapshot. Stop Play, wait for sync, rerun
   preflight. `devflow preview status --session <id> --snapshot Lobby=<digest>` reports
   whether a restart is required.
4. `devflow preview stop --session <id>` closes the windows without saving and stops
   their Rojo servers and watcher.

Closing a preview Studio also retires that window's Rojo server and launcher after
a ten-second grace period. Other windows in the session keep syncing; once none
remain, the watcher exits and records the session as stopped. Source changes are
checked every five seconds, with shared paths scanned once per session. Explicit
`preview stop` is still the preferred way to finish a preview. Session logs and
local place copies are retained for inspection. Passing the full `session.json`
path to `preview stop --session` also works outside a checkout or after its
worktree has been removed. Reused process IDs are never terminated.

The game side contract: in Studio, read `workspace:GetAttribute(gameSessionAttribute)`
and namespace DataStores by it, so concurrent previews never share saves.

## Suggested AGENTS.md section

```markdown
- Never work from a checkout behind origin/main. devflow is the per-machine default, not
  a requirement. Where it is installed, run `devflow check`; STALE means the checkout's
  code, instructions and state are older than origin/main, so work from a task worktree
  of fetched origin/main instead, and report its other warnings.
- Where devflow is missing, ask the developer once whether they want it. If yes, follow
  the devflow README Install section: do the agent steps, run `devflow setup`, relay its
  user steps. A developer who opts out records that in their own machine-local agent
  instructions; then use `git fetch origin` and `git rev-list --count HEAD..origin/main`
  (non-zero = STALE) and their own sync/preview method.
- Mirrors (devflow.json mirrorBranches) update themselves; never edit in them.
- Preview with `devflow preview start`; follow the connector review / preflight / stop
  steps in the roblox-devflow README. A missing Open Cloud key or connector is an
  owner step: name it, continue on stale baselines, and say so. Without devflow, still
  test the task worktree's current code, keep preview saves away from production data,
  and never save or publish the preview copy.
```

Opting out leaves nothing behind: `devflow uninstall`, `rojo plugin install` (stock
plugin), then delete `%LOCALAPPDATA%\devflow` and its Rokit/PATH entry.

## Building

```
rokit install
for t in tests/*.luau; do lune run $t; done
lune setup && luau-lsp analyze --platform=standard src scripts   # strict types (src/.luaurc)
lune run scripts/build.luau --zip    # dist/devflow.exe and the release zip
```

Release: tag `vX.Y.Z` and attach `roblox-devflow-X.Y.Z-windows-x86_64.zip`
(`gh release create vX.Y.Z dist/*.zip`). For local testing without installing, set
`DEVFLOW_SELF` to the built exe so preview watchers use it.

The plugin patch is anchored to Rojo 7.7.0 source; a different Rojo version is refused
until the anchors are checked.
