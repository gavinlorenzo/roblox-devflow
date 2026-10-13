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
- **Preview baselines**: local `.rbxl` copies of each place's asset source (normally
  production), downloaded with Open Cloud when the published version changes.
  Art, maps and settings come from these; code always comes from the worktree.
- **Previews** (`devflow preview start`): throwaway local Studio copies of the
  baselines, each with its own Rojo server, session id and connector-reviewed initial
  sync. A verifier compares editor source with a fresh Rojo build before every Play.
  Nothing is published and the copies are never saved.

## Install

1. [Rokit](https://github.com/rojo-rbx/rokit) 1.x. The repository is private, so
   authenticate once with a GitHub token that can read it:
   `rokit authenticate github --token <token>`
2. `rokit add --global gavinlorenzo/roblox-devflow` (trust it when asked). `devflow`
   is now on PATH everywhere. Update with `rokit update --global`.
3. The project's own tools (Rojo 7.7.0, Wally, ...) come from its `aftman.toml` or
   `rokit.toml`. Run `rokit trust <tool>` for each once, so unattended dependency
   refreshes can install them.
4. In a checkout of the project:
   - `devflow plugin install`: backs up and patches the Rojo Studio plugin with the
     preview bridge (ordinary Rojo use is unchanged). Restart Studio windows afterwards.
   - `devflow key set`: stores your Open Cloud key (below), DPAPI-encrypted for your
     Windows user under `%LOCALAPPDATA%\devflow`. Never paste it into chat or a file.
   - `devflow baselines --refresh`
   - `devflow rojo restart` and `devflow install` if this machine keeps mirrors.
5. Install the Roblox Studio MCP connector if agents will drive previews.

### Open Cloud key

Creator Hub -> Open Cloud -> **API Keys** (labelled "API Extensions" in some layouts)
-> Create API Key:

- Access permissions: **legacy-asset** -> **manage**. Nothing else is needed.
- Restrict by experience: off. Restrict IP addresses: off. Expiration: none
  (Roblox expires keys unused for 60 days; the scheduled update keeps it in use).
- The key acts as you: you need edit access to every asset-source place. For
  group-owned places, ask the group owner for a role with place edit access.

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

The game side contract: in Studio, read `workspace:GetAttribute(gameSessionAttribute)`
and namespace DataStores by it, so concurrent previews never share saves.

## Suggested AGENTS.md section

```markdown
- Start every session with `devflow check` in the checkout you will use. STALE means its
  code, instructions and state are older than origin/main: work from a task worktree of
  fetched origin/main instead. Report its other warnings.
- Mirrors (devflow.json mirrorBranches) update themselves; never edit in them.
- Preview with `devflow preview start`; follow the connector review / preflight / stop
  steps in the roblox-devflow README. A missing Open Cloud key or connector is an
  owner step: name it, continue on stale baselines, and say so.
```

## Building

```
rokit install
for t in tests/*.luau; do lune run $t; done
lune run scripts/build.luau --zip    # dist/devflow.exe and the release zip
```

Release: tag `vX.Y.Z` and attach `roblox-devflow-X.Y.Z-windows-x86_64.zip`
(`gh release create vX.Y.Z dist/*.zip`). For local testing without installing, set
`DEVFLOW_SELF` to the built exe so preview watchers use it.

The plugin patch is anchored to Rojo 7.7.0 source; a different Rojo version is refused
until the anchors are checked.
