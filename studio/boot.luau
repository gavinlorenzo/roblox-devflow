-- Runs inside a preview's Edit datamodel at launch (Studio --task RunScript).
-- devflow fills the double-underscore placeholders for each session.
assert(#game:GetService("Players"):GetPlayers() == 0, "Team Create detected: refusing preview")
-- 0 means devflow.json gives this place no preview identity; DataStores then stay unavailable.
if __PLACE__ ~= 0 then
	game:SetUniverseId(__UNIVERSE__)
	game:SetPlaceId(__PLACE__)
end
local metadata = {
	DevflowSession = "__SESSION__",
	DevflowSourceSha = "__SOURCE_SHA__",
	DevflowSourceDirty = __SOURCE_DIRTY__,
	DevflowWorktree = [==[__WORKTREE__]==],
	DevflowBranch = [==[__BRANCH__]==],
	DevflowBaseSha = "__BASE_SHA__",
	DevflowProject = "__PROJECT__",
	DevflowBase = "__BASE__",
	DevflowPort = __PORT__,
}
for name, value in metadata do
	workspace:SetAttribute(name, value)
end
-- The game reads this attribute (only in Studio) to keep preview saves separate.
local gameAttribute = "__GAME_ATTRIBUTE__"
if gameAttribute ~= "" then
	workspace:SetAttribute(gameAttribute, "__SESSION__")
end
print("DEVFLOW_PREVIEW_READY", "__SESSION__", game.Name, game.PlaceId, game.GameId)
-- Rojo delivers the close signal to this Edit datamodel even during Play.
local run = game:GetService("RunService")
local wasRunning = false
while true do
	if run:IsRunning() and not wasRunning then
		local verified = workspace:GetAttribute("DevflowVerifiedDigest")
		if verified then
			workspace:SetAttribute("DevflowPlayDigest", verified)
		else
			warn("[devflow] Unverified snapshot. Stop Play and run preflight in Edit.")
		end
	end
	wasRunning = run:IsRunning()
	local close = game:GetService("ServerStorage"):FindFirstChild("__DevflowClose")
	if close and close:IsA("BoolValue") and close.Value then
		run:Stop()
		task.wait(1)
		assert(not run:IsRunning(), "Stop Play before closing")
		break
	end
	task.wait(0.1)
end
print("DEVFLOW_PREVIEW_CLOSED", "__SESSION__")
