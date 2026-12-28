-- Compares every script in the place with the ones that devflow built. EXPECTED counts
-- lines of path, class and source hash; the result names only the differences, because
-- Studio's MCP server cuts long replies short.
local EncodingService = game:GetService("EncodingService")
local ScriptEditorService = game:GetService("ScriptEditorService")
local expected = game:GetService("HttpService"):JSONDecode(EXPECTED)
local problems = {}
local checked = 0
for _, service in game:GetService("HttpService"):JSONDecode(SERVICES) do
	local found = game:FindFirstChild(service)
	for _, item in if found then found:GetDescendants() else {} do
		if item:IsA("LuaSourceContainer") then
			local names = {}
			local node = item
			while node ~= game do
				table.insert(names, 1, node.Name)
				node = node.Parent
			end
			local source = ScriptEditorService:GetEditorSource(item):gsub("\r\n", "\n")
			local hash = EncodingService:ComputeStringHash(source, Enum.HashAlgorithm.Sha256):gsub(".", function(char)
				return string.format("%02x", string.byte(char))
			end)
			local line = table.concat(names, "/") .. "\t" .. item.ClassName .. "\t" .. hash
			if (expected[line] or 0) > 0 then
				expected[line] -= 1
			else
				table.insert(problems, "in Studio but not in the build: " .. table.concat(names, "/"))
			end
			checked += 1
			if checked % 100 == 0 then
				task.wait()
			end
		end
	end
end
for line, count in expected do
	if count > 0 then
		table.insert(problems, "different or missing in Studio: " .. line:split("\t")[1])
	end
end
table.sort(problems)
return { count = #problems, first = table.concat(problems, "\n  ", 1, math.min(#problems, 10)) }
