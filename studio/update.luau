-- Writes changed scripts into the open Edit datamodel.
local ScriptEditorService = game:GetService("ScriptEditorService")
local changes = game:GetService("HttpService"):JSONDecode(CHANGES)
local function find(path, count, create)
	local node = game
	for index = 1, count do
		local child = node:FindFirstChild(path[index])
		if not child and create then
			child = Instance.new("Folder")
			child.Name = path[index]
			child.Parent = node
		end
		if not child then
			return nil
		end
		node = child
	end
	return node
end
for _, path in changes.removed do
	local item = find(path, #path, false)
	if item then
		item:Destroy()
	end
end
for _, change in changes.written do
	local parent = find(change.path, #change.path - 1, true)
	local item = parent:FindFirstChild(change.path[#change.path])
	if not item then
		item = Instance.new(change.class)
		item.Name = change.path[#change.path]
		if change.runContext then
			item.RunContext = Enum.RunContext[change.runContext]
		end
		item.Parent = parent
	end
	ScriptEditorService:UpdateSourceAsync(item, function()
		return change.source
	end)
end
for name, value in changes.attributes do
	workspace:SetAttribute(name, value)
end
return true
