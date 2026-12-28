# roblox-devflow

devflow lets you and your coding agents test a branch of a Roblox game in its own Studio window. It opens a throwaway local copy of the place, syncs one git worktree into it with Rojo, and checks that Studio has exactly that worktree's scripts before you press Play. Several branches can be open at once, and devflow never publishes or saves the copies.

You need Windows, Git, Roblox Studio and a [Rojo](https://rojo.space) project in a repository with an `origin` remote. devflow supports Rojo 7.7.0 to 7.8.1.

## Install

### With a coding agent

Paste this into Claude Code, Codex or another agent that can run commands, from your game's folder:

```
Set up devflow for this game. Read https://raw.githubusercontent.com/gavinlorenzo/roblox-devflow/main/skill/SKILL.md and follow "Set up a project". Do every step you can, and ask me only for the steps marked User.
```

### By hand

1. Install [Rokit](https://github.com/rojo-rbx/rokit), which installs Roblox command-line tools. In PowerShell:

   ```
   Invoke-RestMethod https://raw.githubusercontent.com/rojo-rbx/rokit/main/scripts/install.ps1 | Invoke-Expression
   ```

2. Open a new terminal and install devflow:

   ```
   rokit trust gavinlorenzo/roblox-devflow
   rokit add --global gavinlorenzo/roblox-devflow
   devflow skill install
   ```

   `devflow skill install` teaches Claude Code and Codex how to use devflow. Add `--project` to put the skill in the repository for your whole team. To update devflow later, run `rokit update --global`, then `devflow skill install` again.
3. In your game's repository, run:

   ```
   devflow init
   devflow setup
   ```

   `init` finds your Rojo projects and writes `devflow.json`. `setup` installs what is missing and lists anything left to do. You can run it as many times as you like.
4. Turn on Studio's built-in MCP server so that your agent can control Studio. In Studio, open Assistant, click **… > Manage MCP Servers**, and turn on **Enable Studio as MCP server**. Turn on your AI client under **Quick connect**, then restart the client. Roblox has [a guide](https://create.roblox.com/docs/studio/mcp).

Then commit `devflow.json`, make a branch, and run `devflow preview start`.

### If your map is only in the published place

By default, a preview contains what Rojo builds from your repository. If your map, art or settings are only in the published place, set [`assetSource`](#devflowjson) to that place's ID. Previews then start from a copy of it, called a baseline, and your code comes from the worktree. devflow needs an [Open Cloud key](#open-cloud-key) to download the copy, and downloads a new one when you publish.

### What devflow changes on your machine

- `devflow setup` replaces the installed Rojo Studio plugin with a patched copy. Backups go in `%LOCALAPPDATA%\devflow\plugin-backups`.
- `devflow setup` trusts the Rokit tools that the project pins and runs the `dependencies.setup` command in `devflow.json`. The scheduled update can run that command again when dependencies change. Only use devflow with repositories you trust.
- The scheduled task runs every 5 minutes as your Windows user. `devflow setup` adds it only when the machine has a mirror.
- `devflow preview start` updates Roblox Studio if it is out of date and no Studio window is open.

[Uninstall](#uninstall) explains how to undo this.

### Open Cloud key

You only need a key when a place sets `assetSource`. Create it, then run `devflow key set` and paste it into the window that opens. Never paste it into a chat with an agent.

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

`devflow init` writes the required fields: `name`, `repository.origins` and `places`. This example uses every common option:

```json
{
  "name": "mygame",
  "repository": {
    "origins": ["git@github.com:me/mygame.git"],
    "mainBranch": "main",
    "mirrorBranches": ["main", "dev/local"]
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
    "manifests": ["wally.toml", "wally.lock"],
    "setup": ["wally", "install"]
  }
}
```

| Field | Meaning |
|---|---|
| `name` | The folder name, and the scheduled task name (`devflow <name>`). |
| `repository.origins` | The repositories that this file is for. devflow refuses to preview from any other origin. SSH and HTTPS URLs of the same repository both match. |
| `mirrorBranches` | Branches whose checkouts are [mirrors](#mirrors). The default is none. |
| `serveBranch` | The mirror that the `servePort` Rojo servers serve. The default is the last mirror branch. |
| `localSectionFile` | The file in which a mirror can carry one appended local-only section. Use `false` for none. |
| `places[].project` | The Rojo project, as a path relative to the repository root. |
| `places[].servePort` | The port of the place's long-running mirror Rojo server. |
| `places[].assetSource` | The place whose published version previews start from. This is usually production. Leave it out to start from what Rojo builds. |
| `places[].previewPlace` | The place id that previews pretend to be, inside `preview.universe`. Use a place you own, never production, so that preview DataStores stay separate. Without it, previews have no DataStores. |
| `preview.gameSessionAttribute` | The Workspace attribute that devflow sets to the session id. The game should namespace its Studio DataStores by it. |
| `preview.requiredPaths` / `requiredContent` | Worktree preconditions that devflow checks before a preview starts. |
| `preview.verifyServices` | The services whose scripts the verifier compares. The default is the six code services. |
| `dependencies` | The setup command that devflow reruns in a mirror when one of the `manifests` changes. |

The scheduled task runs `devflow update --config <machine copy>`. `devflow install` and `devflow setup` refresh the machine copy of `devflow.json`. devflow uses the machine copy only while a mirror's commit is older than its `devflow.json`, so a project can adopt devflow before the change reaches main.

## Previews

```
devflow preview start                      # every place, from the current worktree
devflow preview start --places Lobby       # one place
devflow preview stop --session <id>
```

The worktree must be on a named branch that contains the latest `origin/main`.

1. Find each window by the name that `start` prints: `<worktree folder>-<Place>-<first 8 characters of the session id>.rbxl`.
2. If the preview started from a baseline, approve its first sync. Read `workspace.DevflowPatch`, review the removals and anything marked `UpdatedOutsideSource`, then set `workspace.DevflowApprove` to its `Token`. Previews built from the worktree skip this step.
3. Before every Play, run the script from `devflow preview preflight` in that window's Edit model. Play only if the script succeeds. A label in the window also shows SYNCED or STALE.
4. Edits sync automatically in Edit mode, but Play runs a frozen snapshot. To test new edits, stop Play, wait about 5 seconds, and run the preflight again.
5. Run `devflow preview stop --session <id>`. It closes the windows without saving and deletes the place copies. Logs stay.

Your agent does all of this when it has the [skill](skill/SKILL.md). `devflow preview clean` deletes the place copies of finished sessions, including ones cut off by a restart. If you close a preview window yourself, devflow stops its Rojo server after about 10 seconds.

Concurrent previews that use the same `previewPlace` share its DataStores. To keep their saves apart, set `gameSessionAttribute`, read `workspace:GetAttribute(gameSessionAttribute)` in your game when it runs in Studio, and add that value to your DataStore names.

## Mirrors

A mirror is a checkout that only follows main, such as your original clone while all work happens in worktrees. Mirrors are off until you list their branches in `mirrorBranches`.

- A scheduled task fast-forwards each mirror every 5 minutes, unless the mirror has uncommitted work or commits of its own.
- It keeps one local-only section at the end of `AGENTS.md`, and reruns the dependency setup when a manifest changes.
- If you left the original clone on an old commit, the update switches it back to main when nothing would be lost.
- If places set `servePort`, devflow also runs a Rojo server for each from the mirror. `devflow setup --mirror <directory>` creates the mirror for `serveBranch`.

`devflow check` reports whether this checkout is behind `origin/main` (exit code 2), and whether the mirrors, their Rojo servers, the baselines and the scheduled update are working.

## Uninstall

1. Run `devflow uninstall`.
2. Run `rojo plugin install` to restore the stock plugin.
3. Delete `%LOCALAPPDATA%\devflow`, which includes your saved key, and remove devflow from Rokit's global tools.

## Building

```
rokit install
lune run scripts/build.luau --zip    # dist/devflow.exe and the release zip
for t in tests/*.luau; do lune run $t; done
lune setup && luau-lsp analyze --platform=standard src scripts   # strict types (src/.luaurc)
```

To release, tag `vX.Y.Z` and attach `roblox-devflow-X.Y.Z-windows-x86_64.zip`:

`gh release create vX.Y.Z dist/*.zip`

To test locally without installing, set `DEVFLOW_SELF` to the built exe so that preview watchers use it.

The plugin patch depends on exact lines in Rojo's plugin source. To support another Rojo version, add it to `Rojo.SUPPORTED` in `src/rojo.luau` and download each supported release's `Rojo.rbxm` into one folder as `Rojo-<version>.rbxm`. Then run `lune run tests/config.luau <folder>` and try a preview.

## License

[MIT](LICENSE). The released `devflow.exe` includes the [Lune](https://github.com/lune-org/lune) runtime, which is licensed under MPL-2.0.
