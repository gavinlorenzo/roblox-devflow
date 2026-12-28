-- Runs in a devflow window's Edit datamodel, through Studio's --task RunScript, which
-- is the only place that may set these ids. 0 means the place has no test ids.
assert(#game:GetService("Players"):GetPlayers() == 0, "Team Create is on in this file; devflow only opens local copies")
if __PLACE__ ~= 0 then
	game:SetUniverseId(__UNIVERSE__)
	game:SetPlaceId(__PLACE__)
end

-- Remembers what someone builds in this window, so devflow never reopens it and loses the work.
local built = {}
local function record()
	local paths = {}
	for item, path in built do
		if item:IsDescendantOf(game) and #paths < 50 then
			table.insert(paths, item:GetFullName())
		elseif not item:IsDescendantOf(game) then
			built[item] = nil
		end
	end
	table.sort(paths)
	workspace:SetAttribute("DevflowBuilt", table.concat(paths, "\n"))
end
local pending = false
local function changed()
	if not pending then
		pending = true
		task.defer(function()
			pending = false
			record()
		end)
	end
end
for _, name in { "Workspace", "Lighting", "MaterialService", "ReplicatedFirst", "ReplicatedStorage", "ServerStorage", "SoundService", "StarterGui", "StarterPack", "StarterPlayer" } do
	game:GetService(name).DescendantAdded:Connect(function(item)
		if item:IsA("LuaSourceContainer") or item:IsA("Folder") or item:IsA("Camera") or not item.Archivable then
			return
		end
		local parent = item.Parent
		while parent and parent ~= game do
			if built[parent] then
				return
			end
			parent = parent.Parent
		end
		built[item] = true
		changed()
	end)
end
workspace:GetAttributeChangedSignal("DevflowCaptured"):Connect(function()
	local captured = workspace:GetAttribute("DevflowCaptured")
	for item in built do
		local path = item:GetFullName()
		if path == captured or path:sub(1, #captured + 1) == captured .. "." then
			built[item] = nil
		end
	end
	record()
end)

workspace:SetAttribute("DevflowReady", true)
-- Studio quits without saving when this script ends.
while not workspace:GetAttribute("DevflowClose") do
	task.wait(0.2)
end
