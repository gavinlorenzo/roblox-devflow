--!strict
-- Expected scripts for a preview, read from a Rojo build of the worktree. The
-- Studio verifier compares live editor source against this list before Play.
local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local Util = require("./util")

local Manifest = {}

export type Entry = { Path: { string }, Class: string, Hash: string }
export type Metadata = {
	Session: string,
	Worktree: string,
	Project: string,
	Branch: string,
	BaseSha: string,
	SourceSha: string,
	SourceDirty: boolean,
	AssetHash: string?,
}
-- The fields devflow reads back; the Studio verifier reads the rest.
export type Readback = { Ready: boolean, Digest: string? }

-- Every folder directly below a service that holds built scripts is source-owned:
-- a script there that the build lacks is a stale leftover from the saved place.
-- `optOuts` (Rojo.optOuts) exempts folders the project marks as Studio-managed.
function Manifest.build(buildFile: string, metadata: Metadata, services: { string }, optOuts: { { string } }): { [string]: any }
	local model = roblox.deserializePlace(fs.readFile(buildFile))
	local entries: { Entry } = {}
	local roots: { [string]: { string } } = {}
	for _, item in model:GetDescendants() do
		if item:IsA("LuaSourceContainer") then
			local path = {}
			local node: roblox.Instance? = item
			while node and node.Parent do
				table.insert(path, 1, node.Name)
				node = node.Parent
			end
			if table.find(services, path[1]) then
				local source = ((item :: any).Source :: string):gsub("\r\n", "\n")
				table.insert(entries, { Path = path, Class = item.ClassName, Hash = serde.hash("sha256", source) })
				if #path >= 2 then
					roots[path[1] .. "." .. path[2]] = { path[1], path[2] }
				end
			end
		end
	end
	table.sort(entries, function(a, b)
		return table.concat(a.Path, "/") < table.concat(b.Path, "/")
	end)
	assert(#entries > 0 and #entries <= 20000, "unexpected script count in Rojo build")
	local present = {}
	for _, root in roots do
		local exempt = false
		for _, path in optOuts do
			if path[1] == root[1] and path[2] == root[2] then
				exempt = true
			end
		end
		if not exempt then
			table.insert(present, root)
		end
	end
	table.sort(present, function(a, b)
		return table.concat(a, ".") < table.concat(b, ".")
	end)
	local manifest: { [string]: any } = table.clone(metadata)
	manifest.Entries = entries
	manifest.Roots = present
	manifest.Digest = serde.hash("sha256", serde.encode("json", entries))
	manifest.Ready = true
	return manifest
end

-- The StringValue model Rojo maps into ServerStorage.__DevflowSource.
function Manifest.write(file: string, manifest: { [string]: any })
	Util.writeAtomic(file, serde.encode("json", { ClassName = "StringValue", Properties = { Value = serde.encode("json", manifest) } }))
end

function Manifest.invalidate(file: string)
	Manifest.write(file, { Ready = false })
end

function Manifest.read(file: string): Readback
	local model = serde.decode("json", fs.readFile(file))
	return serde.decode("json", model.Properties.Value)
end

return Manifest
