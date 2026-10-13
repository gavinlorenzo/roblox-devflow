-- Execute via the Studio connector in the verified preview's Edit model directly
-- before start_stop_play. This inspector has no gameplay/profile lifecycle.
assert(game:GetService('RunService'):IsEdit(), 'Stop Play before verifying the next snapshot')
local session = workspace:GetAttribute('DevflowSession')
assert(type(session)=='string' and #session==32, 'Select the managed preview, not staging/production')
local module = game:GetService('ServerStorage'):FindFirstChild('__DevflowVerify')
assert(module, 'Wait for the initial source sync')
local valid, digest, manifest = require(module).check()
assert(valid, 'Preview source is not ready: '..tostring(digest))
assert(game:GetService('RunService'):IsEdit(), 'Studio changed mode during verification; rerun in Edit')
workspace:SetAttribute('DevflowVerifiedDigest',digest)
workspace:SetAttribute('DevflowExpectedDigest',digest)
workspace:SetAttribute('DevflowPlayDigest',digest)
workspace:SetAttribute('DevflowSyncState','SYNCED')
return { Session=session, Worktree=manifest.Worktree, Branch=manifest.Branch,
    SourceSha=manifest.SourceSha, SourceDirty=manifest.SourceDirty, Digest=digest,
    ScriptCount=#manifest.Entries, AssetHash=manifest.AssetHash }
