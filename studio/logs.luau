-- Errors, warnings and the latest prints from one datamodel, short enough for one MCP reply.
local counts, order, prints = {}, {}, {}
for _, entry in game:GetService("LogService"):GetLogHistory() do
	local kind = entry.messageType.Name:gsub("^Message", "")
	local text = entry.message:sub(1, 1500)
	if kind == "Error" or kind == "Warning" then
		local key = kind .. text
		if not counts[key] then
			counts[key] = { kind = kind, text = text, count = 0 }
			table.insert(order, counts[key])
		end
		counts[key].count += 1
	else
		table.insert(prints, { kind = kind, text = text:sub(1, 500), count = 1 })
	end
end
local result, size = {}, 0
local function add(entry)
	size += #entry.text + 50
	if size < 60000 then
		table.insert(result, entry)
	end
end
for _, kind in { "Error", "Warning" } do
	for _, entry in order do
		if entry.kind == kind then
			add(entry)
		end
	end
end
for index = math.max(1, #prints - 60), #prints do
	add(prints[index])
end
return result
