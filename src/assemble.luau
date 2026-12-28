--!strict
-- Puts a Rojo build into a copy of a saved place, following the project's sync
-- rules, so Studio can open the result with the worktree's code already in it.
--   A node without $path keeps the saved instance and takes only the properties and
--   attributes that the project sets on it.
--   A node with $path, and everything under it, comes from the build.
--   $ignoreUnknownInstances decides whether other saved children stay. As in Rojo,
--   it defaults to false for a node with $path and true for one without.
local roblox = require("@lune/roblox")

local Assemble = {}

-- Saved content that the project's rules deleted or replaced, apart from scripts and folders.
export type Report = { removed: { string } }

local function childNamed(parent: any, name: string, path: string): any
	local found = nil
	for _, child in parent:GetChildren() do
		if child.Name == name then
			if found then
				error(`{path} has two children named {name}, so devflow cannot tell which one the project means`, 0)
			end
			found = child
		end
	end
	return found
end

local function keepsUnknown(node: any): boolean
	if node["$ignoreUnknownInstances"] ~= nil then
		return node["$ignoreUnknownInstances"]
	end
	return node["$path"] == nil
end

local function isContent(instance: any): boolean
	return not instance:IsA("LuaSourceContainer") and not instance:IsA("Folder")
end

function Assemble.apply(project: any, built: any, place: any): Report
	local report: Report = { removed = {} }

	local function note(instance: any, path: string)
		if isContent(instance) then
			table.insert(report.removed, `{path} ({instance.ClassName})`)
		else
			for _, child in instance:GetChildren() do
				note(child, `{path}.{child.Name}`)
			end
		end
	end

	-- Moves the saved children that the rules keep into the built replacement, and
	-- notes the content that has no counterpart in it. Like Rojo, it also keeps saved
	-- attributes and tags when the build sets none.
	local function carry(node: any?, saved: any, replacement: any, path: string)
		if saved.ClassName == replacement.ClassName then
			if next(replacement:GetAttributes()) == nil then
				for name, value in saved:GetAttributes() do
					replacement:SetAttribute(name, value)
				end
			end
			if #replacement:GetTags() == 0 then
				for _, tag in saved:GetTags() do
					replacement:AddTag(tag)
				end
			end
		end
		local names = {}
		for _, child in replacement:GetChildren() do
			names[child.Name] = child
		end
		for _, child in saved:GetChildren() do
			local childPath = `{path}.{child.Name}`
			local counterpart = names[child.Name]
			if counterpart == nil then
				if node and keepsUnknown(node) then
					child.Parent = replacement
				else
					note(child, childPath)
				end
			else
				local childNode = node and node[child.Name]
				carry(if type(childNode) == "table" then childNode else nil, child, counterpart, childPath)
			end
		end
	end

	local function apply(node: any, parent: any, instance: any, path: string)
		local saved = childNamed(parent, instance.Name, path)
		local isService = parent == place
		if saved == nil then
			instance:Clone().Parent = parent
			return
		end
		if not isService and (node["$path"] ~= nil or saved.ClassName ~= instance.ClassName) then
			local replacement = instance:Clone()
			carry(node, saved, replacement, path)
			saved:Destroy()
			replacement.Parent = parent
			return
		end
		for property in node["$properties"] or {} do
			saved[property] = instance[property]
		end
		for name in node["$attributes"] or {} do
			saved:SetAttribute(name, instance:GetAttribute(name))
		end
		local names = {}
		for _, child in instance:GetChildren() do
			names[child.Name] = true
			-- A service's $path children have no node of their own; they come from the build.
			local childNode = if type(node[child.Name]) == "table" then node[child.Name] else { ["$path"] = "" }
			apply(childNode, saved, child, `{path}.{child.Name}`)
		end
		if not keepsUnknown(node) then
			for _, child in saved:GetChildren() do
				if not names[child.Name] then
					note(child, `{path}.{child.Name}`)
					child:Destroy()
				end
			end
		end
	end

	for _, service in built:GetChildren() do
		local node = project.tree[service.Name]
		if type(node) == "table" then
			apply(node, place, service, service.Name)
		end
	end
	table.sort(report.removed)
	return report
end

function Assemble.read(contents: string): any
	return roblox.deserializePlace(contents)
end

return Assemble
