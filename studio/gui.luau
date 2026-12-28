-- The buttons that a player can see and press now, or the place to click one.
-- WANTED is a path, a button's name or its text; nil lists every button.
local player = game:GetService("Players").LocalPlayer
local screen = workspace.CurrentCamera.ViewportSize
local inset = game:GetService("GuiService"):GetGuiInset()

local function trim(text)
	return text:gsub("<[^>]+>", ""):gsub("%s+", " "):match("^%s*(.-)%s*$")
end

local function pathOf(object)
	return (object:GetFullName():gsub("^Players%.[^.]+%.", "LocalPlayer."))
end

local function textOf(button)
	local parts = { if button:IsA("TextButton") and button.TextTransparency < 1 then button.Text else "" }
	for _, child in button:GetDescendants() do
		if child:IsA("TextLabel") and child.Visible and child.TextTransparency < 1 then
			table.insert(parts, child.Text)
		end
	end
	return trim(table.concat(parts, " "))
end

-- The middle of the part of the button that is on screen, or nil when none is.
local function visibleCenter(button)
	local low, high = button.AbsolutePosition, button.AbsolutePosition + button.AbsoluteSize
	low = low:Max(-inset)
	high = high:Min(screen - inset)
	local node = button
	while not node:IsA("LayerCollector") do
		if node:IsA("GuiObject") then
			if not node.Visible then
				return nil
			end
			if node ~= button and node.ClipsDescendants then
				low = low:Max(node.AbsolutePosition)
				high = high:Min(node.AbsolutePosition + node.AbsoluteSize)
			end
		end
		node = node.Parent
		if not node then
			return nil
		end
	end
	if not node:IsA("ScreenGui") or not node.Enabled or high.X - low.X < 2 or high.Y - low.Y < 2 then
		return nil
	end
	return (low + high) / 2
end

-- Another button on top would take the click.
local function coveredBy(button, center)
	for _, object in player.PlayerGui:GetGuiObjectsAtPosition(center.X, center.Y) do
		if object == button or object:IsDescendantOf(button) then
			return nil
		elseif object:IsA("GuiButton") and object.Active and not object:IsAncestorOf(button) then
			return object
		end
	end
	return nil
end

local function visible()
	local buttons = {}
	for _, object in player.PlayerGui:GetDescendants() do
		if object:IsA("GuiButton") then
			local center = visibleCenter(object)
			if center then
				table.insert(buttons, { object = object, center = center })
			end
		end
	end
	return buttons
end

local function list(withPaths)
	local lines = {}
	for _, button in visible() do
		local text = textOf(button.object):sub(1, 60)
		table.insert(lines, `{button.object.Name}{if text ~= "" then ` "{text}"` else ""}{if withPaths then "  " .. pathOf(button.object) else ""}`)
	end
	return table.concat(lines, if withPaths then "\n" else ", "):sub(1, 20000)
end

if not WANTED then
	return list(true)
end

local wanted = WANTED:gsub("^game%.Players%.[^.]+%.", "LocalPlayer.")
local problem, last
local deadline = os.clock() + SECONDS
repeat
	local matches = {}
	for _, button in visible() do
		local object = button.object
		if pathOf(object) == wanted or object.Name == wanted or textOf(object):lower() == wanted:lower() then
			table.insert(matches, button)
		end
	end
	if #matches > 1 then
		local paths = {}
		for _, match in matches do
			table.insert(paths, "  " .. pathOf(match.object))
		end
		problem = `{#matches} buttons match "{WANTED}"; use one of these paths:\n{table.concat(paths, "\n")}`
	elseif #matches == 0 then
		problem = `no button on screen matches "{WANTED}". On screen: {list(false)}`
	else
		local match = matches[1]
		local cover = coveredBy(match.object, match.center)
		if cover then
			problem = `{pathOf(cover)} covers the button "{WANTED}"`
		elseif last and last.object == match.object and last.center == match.center then
			return { x = match.center.X, y = match.center.Y }
		else
			problem = `the button "{WANTED}" did not stop moving`
		end
		last = match
	end
	task.wait(0.15)
until os.clock() > deadline
error(problem, 0)
