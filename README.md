# roblox-devflow

devflow keeps your local copies of a Roblox/Rojo project up to date. It also runs isolated Studio previews of task worktrees and checks that each preview runs the worktree's source. You install it once per machine, and each project has one `devflow.json` file for its settings.

It is built for people who work in several git worktrees at once, often with coding agents, and need to know which code each Studio window is running.

You need Windows, Git, Roblox Studio, [Rokit](https://github.com/rojo-rbx/rokit) 1.x and a project that uses Rojo 7.7.0. devflow refuses other Rojo versions.

devflow has four features:

- **Freshness check** (`devflow check`). It reports:
  - whether this checkout is behind `origin/main`
  - whether the mirror checkouts are current
  - which checkout each local Rojo server serves
  - whether the preview baselines are current
  - whether the scheduled update is installed

  It exits with code 2 when the result is STALE.
- **Mirrors**: checkouts that only follow main, such as the original clone or a `dev/local` worktree that long-running Rojo servers serve.
  - A scheduled task fast-forwards each mirror every few minutes, when nothing in it is pending.
  - The update keeps one local-only section appended to `AGENTS.md`.
  - It reruns dependency setup when the dependency manifests change.
  - Connected Studio windows get the new code through Rojo.
  - If someone checked out a commit in the original clone, it is on a detached HEAD. The update switches it back to main if the clone is clean and nothing on it or on local main is missing from origin/main. Otherwise `check` tells you why it can't.
- **Preview baselines**: local `.rbxl` copies of each place's asset source, which is normally production.
  - devflow downloads a new copy with Open Cloud when the published version changes.
  - Art, maps and settings come from the baselines. Code always comes from the worktree.
- **Previews** (`devflow preview start`): throwaway local Studio copies of the baselines.
  - Each preview gets its own Rojo server and session id, and you review its first sync through the connector.
  - Before every Play, a verifier compares the editor's source with a fresh Rojo build.
  - devflow never publishes anything and never saves the copies.

## Install

You can run these steps yourself or have a coding agent run them.

1. Install devflow:

   ```
   rokit trust gavinlorenzo/roblox-devflow
   rokit add --global gavinlorenzo/roblox-devflow
   ```

   To update later, run `rokit update --global`.
2. Add a [`devflow.json`](#devflowjson) to the root of your project's repository.
3. Create an [Open Cloud key](#open-cloud-key) and run `devflow key set`. It opens a separate window for the key. If an agent is doing the setup, it can run this command, but paste the key into that window yourself and never into the chat.
4. From a checkout of the project, run `devflow setup`. You can run it as many times as you like. It:
   - trusts and installs the project's pinned tools
   - installs dependencies
   - adds the Rojo preview bridge and backs up the plugin
   - restarts the mirror Rojo servers
   - installs the scheduled update
   - refreshes the baselines when a key exists
   - ends with a list of "Needs attention (agent)" items, which an agent can fix, and "Needs the user" items, which only you can do

   On a machine that should run the long-running Rojo servers, add `--mirror <directory>` to create the serve-branch mirror.
5. Rerun `devflow setup` until only the note about the Studio connector remains, then run `devflow check`.

For agent-driven previews, install the Roblox Studio MCP connector in Studio and in your agent client. Studio windows that were open before a plugin update need a restart.

### What devflow changes on your machine

- `devflow setup` replaces the installed Rojo Studio plugin with a patched copy. Backups go in `%LOCALAPPDATA%\devflow\plugin-backups`.
- `devflow setup` trusts the Rokit tools that the project pins and runs the `dependencies.setup` command in `devflow.json`. The scheduled update can run that command again when dependencies change. Only use devflow with repositories you trust.
- The scheduled task runs every 5 minutes as your Windows user. `devflow setup` adds it only when the machine has a mirror.
- `devflow preview start` updates Roblox Studio if it is out of date and no Studio window is open.

[Uninstall](#uninstall) explains how to undo this.

### Open Cloud key

In Creator Hub, go to Open Cloud > **API Keys** (some layouts call it **API Extensions**) > **Create API Key**, and use these settings:

- **Access permissions**: **legacy-asset** > **manage**. The key needs nothing else.
- **Restrict by experience**: off
- **Restrict IP addresses**: off
- **Expiration**: none. Roblox expires keys that go unused for 60 days, and the scheduled update keeps the key in use.
- The key acts as you, so you need edit access to every asset-source place. For a group-owned place, ask the group owner for a role with edit access to the place.

devflow stores the key under `%LOCALAPPDATA%\devflow`, encrypted with DPAPI for your Windows user. For CI or one-off use, set the `DEVFLOW_OPENCLOUD_KEY` environment variable, which overrides the stored key.

Asset delivery (`legacy-asset`) is currently the only way to get a place file with an API key. The `asset` scopes return only metadata.

If downloads stop working for a reason other than the key, you can update a baseline without the API:

1. Open the asset-source place in Studio.
2. Select **File > Save to File As** and save it as `.rbxl`.
3. Run `devflow baselines import <Place> <file.rbxl>`.

devflow records the copy against the current publish, so `check` reports it as stale again after the next publish.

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
|---|---|
| `name` | The folder name, and the scheduled task name (`devflow <name>`). |
| `repository.origins` | The accepted `origin` URLs. devflow refuses to preview from any other origin. |
| `mirrorBranches` | Branches whose checkouts are mirrors. Never edit in a mirror. |
| `serveBranch` | The mirror that the `servePort` Rojo servers serve. The default is the last mirror branch. |
| `localSectionFile` | The file in which a mirror can carry one appended local-only section. Use `false` for none. |
| `places[].project` | The Rojo project, as a path relative to the repository root. |
| `places[].servePort` | The port of the place's long-running mirror Rojo server. |
| `places[].assetSource` | The place whose published version previews start from. This is usually production. |
| `places[].previewPlace` | The place id that previews pretend to be, inside `preview.universe`. Use a place you own, never production, so that preview DataStores stay separate. |
| `preview.gameSessionAttribute` | The Workspace attribute that devflow sets to the session id. The game should namespace its Studio DataStores by it. |
| `preview.requiredPaths` / `requiredContent` | Worktree preconditions that devflow checks before a preview starts. |
| `preview.verifyServices` | The services whose scripts the verifier compares. The default is the six code services. |
| `dependencies` | The setup command that devflow reruns in a mirror when one of the `manifests` changes. |

The scheduled task runs `devflow update --config <machine copy>`. `devflow install` and `devflow setup` refresh the machine copy of `devflow.json`. devflow uses the machine copy only while a mirror's commit is older than its `devflow.json`, so a project can adopt devflow before the change reaches main.

## Previews (agent workflow)

```
devflow preview start --places Lobby,Arena      # from the task worktree
```

1. For each window, find it with the connector's `list_roblox_studios` tool. The window is named `<worktree folder>-<Place>-<first 8 characters of the session id>.rbxl`. Read `workspace.DevflowPatch`, review the removals and anything marked `UpdatedOutsideSource`, then set `workspace.DevflowApprove` to its `Token`.
2. Before every Play, run the script from `devflow preview preflight` in that window's Edit model. Play only if the script succeeds. The Server and Client `DevflowPlayDigest` must equal its digest.
3. Edits sync automatically in Edit mode, but Play runs a frozen snapshot. To test new edits, stop Play, wait for the sync, and rerun the preflight. `devflow preview status --session <id> --snapshot Lobby=<digest>` tells you whether a restart is required.
4. Run `devflow preview stop --session <id>`. It closes the windows without saving and stops their Rojo servers and the watcher.

If you close a preview Studio window, devflow retires that window's Rojo server and launcher after a 10-second grace period. The other windows in the session keep syncing. When no windows remain, the watcher exits and records the session as stopped. Running `preview stop` is still the preferred way to finish.

- devflow checks for source changes every 5 seconds and scans shared paths once per session.
- devflow keeps the session logs and local place copies so you can inspect them.
- `preview stop --session` also accepts the full path to `session.json`, so it works outside a checkout or after the worktree is removed.
- devflow never terminates a process whose ID was reused.

In Studio, your game must read `workspace:GetAttribute(gameSessionAttribute)` and namespace its DataStores by that value, so concurrent previews never share saves.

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

## Uninstall

1. Run `devflow uninstall`.
2. Run `rojo plugin install` to restore the stock plugin.
3. Delete `%LOCALAPPDATA%\devflow`, which includes your saved key, and remove devflow from Rokit's global tools.

## Building

```
rokit install
for t in tests/*.luau; do lune run $t; done
lune setup && luau-lsp analyze --platform=standard src scripts   # strict types (src/.luaurc)
lune run scripts/build.luau --zip    # dist/devflow.exe and the release zip
```

To release, tag `vX.Y.Z` and attach `roblox-devflow-X.Y.Z-windows-x86_64.zip`:

`gh release create vX.Y.Z dist/*.zip`

To test locally without installing, set `DEVFLOW_SELF` to the built exe so that preview watchers use it.

The plugin patch depends on exact lines in the Rojo 7.7.0 source. To support another Rojo version, check the replacements in `src/plugin.luau` against that version's source, then change `REQUIRED_VERSION` in `src/rojo.luau`.

## License

[MIT](LICENSE). The released `devflow.exe` includes the [Lune](https://github.com/lune-org/lune) runtime, which is licensed under MPL-2.0.
