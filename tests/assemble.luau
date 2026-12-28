-- How a Rojo build is put into a saved place.
local roblox = require("@lune/roblox")
local Assemble = require("../src/assemble")

local function add(parent, class, name, source)
	local item = roblox.Instance.new(class)
	item.Name = name
	if source then
		(item :: any).Source = source
	end
	item.Parent = parent
	return item
end
local function newPlace()
	local place = roblox.Instance.new("DataModel") :: any
	for _, service in { "Workspace", "ReplicatedStorage", "Lighting" } do
		add(place, service, service)
	end
	return place
end

local saved = newPlace()
add(saved.Workspace, "Part", "Map")
saved.Lighting.Brightness = 5
saved.Lighting.ClockTime = 7
local shared = add(saved.ReplicatedStorage, "Folder", "Shared")
shared:SetAttribute("Stamp", "kept")
shared:AddTag("Tagged")
add(shared, "ModuleScript", "Code", "old")
add(shared, "ModuleScript", "Deleted", "old")
add(shared, "Model", "OnlyInStudio")
local kept = add(saved.ReplicatedStorage, "Folder", "Mixed")
add(kept, "Model", "Art")

local built = newPlace()
built.Lighting.Brightness = 2
built.Lighting.ClockTime = 3
add(add(built.ReplicatedStorage, "Folder", "Shared"), "ModuleScript", "Code", "new")
add(add(built.ReplicatedStorage, "Folder", "Mixed"), "ModuleScript", "New", "new")
add(built.Workspace, "Model", "Captured")

local report = Assemble.apply({ tree = {
	["$className"] = "DataModel",
	Workspace = { Captured = { ["$path"] = "Captured.rbxm" } },
	Lighting = { ["$properties"] = { Brightness = 2 } },
	ReplicatedStorage = {
		Shared = { ["$path"] = "shared" },
		Mixed = { ["$path"] = "mixed", ["$ignoreUnknownInstances"] = true },
	},
} }, built, saved)

local storage = saved.ReplicatedStorage
assert(saved.Workspace:FindFirstChild("Map") and saved.Workspace:FindFirstChild("Captured"), "the map or the new model is missing")
assert(saved.Lighting.Brightness == 2, "a project property was not applied")
assert(saved.Lighting.ClockTime == 7, "a property that the project does not set was changed")
assert(storage.Shared.Code.Source == "new", "code did not come from the build")
assert(not storage.Shared:FindFirstChild("Deleted"), "a script that was deleted in git is still there")
assert(storage.Shared:GetAttribute("Stamp") == "kept" and storage.Shared:HasTag("Tagged"), "a saved attribute or tag was lost")
assert(storage.Mixed:FindFirstChild("Art") and storage.Mixed:FindFirstChild("New"), "$ignoreUnknownInstances was not respected")
assert(#report.removed == 1 and report.removed[1] == "ReplicatedStorage.Shared.OnlyInStudio (Model)", "removed art was not reported")

local twice = newPlace()
add(twice.ReplicatedStorage, "Folder", "Shared")
add(twice.ReplicatedStorage, "Folder", "Shared")
local again = newPlace()
add(again.ReplicatedStorage, "Folder", "Shared")
assert(not pcall(Assemble.apply, { tree = { ReplicatedStorage = { Shared = { ["$path"] = "x" } } } }, again, twice), "guessed between two instances with the same name")
print("Assemble: maps, properties, code, attributes, unknown instances and ambiguity pass")
