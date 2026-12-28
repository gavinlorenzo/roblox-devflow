-- Serializes one instance and leaves it in slices, because Studio's MCP server cuts long replies.
local found = { game }
for name in PATH:gsub("^game%.", ""):gmatch("[^.]+") do
	local nextFound = {}
	for _, node in found do
		for _, child in node:GetChildren() do
			if child.Name == name then table.insert(nextFound, child) end
		end
	end
	found = nextFound
end
assert(#found > 0, PATH .. " does not exist in this window")
assert(#found == 1, "there are " .. #found .. " instances at " .. PATH .. "; give the one you want its own name")
assert(found[1].Parent ~= game, "capture something inside " .. PATH .. ", not the whole service")
local bytes = game:GetService("SerializationService"):SerializeInstancesAsync({ found[1] })
local text = buffer.tostring(game:GetService("EncodingService"):Base64Encode(bytes))
local holder = game:GetService("CoreGui"):FindFirstChild("DevflowCapture") or Instance.new("Folder")
holder.Name = "DevflowCapture"
holder:ClearAllChildren()
for start = 1, #text, SLICE_SIZE do
	local part = Instance.new("StringValue")
	part.Name = tostring((start - 1) // SLICE_SIZE + 1)
	part.Value = text:sub(start, start + SLICE_SIZE - 1)
	part.Parent = holder
end
holder.Parent = game:GetService("CoreGui")
return #holder:GetChildren()
