-- The `t` that a test step receives.
local Players = game:GetService("Players")
local t = {}
t.players = Players:GetPlayers()
table.sort(t.players, function(a, b)
	return a.Name < b.Name
end)
t.player = Players.LocalPlayer or t.players[1]

function t.expect(condition, message)
	if not condition then
		error(message or "expectation failed", 2)
	end
	return condition
end

function t.equal(actual, expected, message)
	if actual ~= expected then
		error(`{if message then message .. ": " else ""}expected {tostring(expected)}, got {tostring(actual)}`, 2)
	end
end

-- Waits until the function returns something truthy, and returns it.
function t.eventually(check, seconds, message)
	local deadline = os.clock() + (seconds or 10)
	local last
	repeat
		local ok, value = pcall(check)
		if ok and value then
			return value
		end
		last = if ok then nil else value
		task.wait(0.1)
	until os.clock() > deadline
	error(`{message or "condition"} was still not true after {seconds or 10} seconds{if last then ": " .. tostring(last) else ""}`, 2)
end

-- Finds an instance by path, such as "ReplicatedStorage.Remotes.Buy", waiting for it to exist.
function t.find(path, seconds)
	return t.eventually(function()
		local node = game
		for name in path:gsub("^game%.", ""):gmatch("[^.]+") do
			node = if name == "LocalPlayer" then t.player else node:FindFirstChild(name)
			if not node then
				return nil
			end
		end
		return node
	end, seconds, path)
end

-- Carries a value to later steps. Server values also reach client steps.
function t.save(name, value)
	workspace:SetAttribute("DevflowTest_" .. name, value)
end
function t.load(name)
	return workspace:GetAttribute("DevflowTest_" .. name)
end

return t
