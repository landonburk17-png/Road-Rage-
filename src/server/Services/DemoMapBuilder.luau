--[[
	DemoMapBuilder: the first time the game runs without Workspace.RoadRage.Roads, this builds a
	4-lane test highway with an on-ramp gantry, an exit gantry and lane waypoints, so traffic works
	in an empty baseplate. Set Config.Demo.BuildIfMissing = false once your real roads are set up.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local DemoMapBuilder = {}

local function part(parent: Instance, name: string, size: Vector3, position: Vector3, color: Color3, material: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.Position = position
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function gantry(parent: Instance, name: string, position: Vector3, width: number, text: string, color: Color3)
	local model = Instance.new("Model")
	model.Name = name .. "Gantry"
	local steel = Color3.fromRGB(90, 90, 95)
	part(model, "PostL", Vector3.new(2, 22, 2), position + Vector3.new(-width / 2 - 2, 11, 0), steel)
	part(model, "PostR", Vector3.new(2, 22, 2), position + Vector3.new(width / 2 + 2, 11, 0), steel)
	local sign = part(model, "Sign", Vector3.new(width + 6, 6, 1), position + Vector3.new(0, 21, 0), color)
	sign.CanCollide = false
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Back -- drivers head toward -Z, so they see the +Z (Back) face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 20
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	gui.Parent = sign
	model.Parent = parent
end

local function marker(parent: Instance, name: string, position: Vector3, width: number)
	local p = part(parent, name, Vector3.new(width, 1, 1), position + Vector3.new(0, 0.5, 0), Color3.new(1, 1, 1))
	p.Transparency = 1
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
end

function DemoMapBuilder.buildIfMissing(): boolean
	if not Config.Demo.BuildIfMissing then
		return false
	end
	local existingRoot = workspace:FindFirstChild(Config.Map.RootFolderName)
	if existingRoot and existingRoot:FindFirstChild(Config.Map.RoadsFolderName) then
		return false
	end

	local demo = Config.Demo
	local laneWidth = Config.Map.LaneWidth
	local origin = demo.Origin
	local length = demo.Length
	local lanesWidth = demo.Lanes * laneWidth
	local roadWidth = lanesWidth + 16 -- 8-stud shoulders
	local forward = Vector3.new(0, 0, -1)

	local root = existingRoot or Instance.new("Folder")
	root.Name = Config.Map.RootFolderName
	local roads = Instance.new("Folder")
	roads.Name = Config.Map.RoadsFolderName
	local road = Instance.new("Model")
	road.Name = "DemoHighway"
	road:SetAttribute("SpeedLimit", Config.Map.DefaultSpeedLimit)
	local scenery = Instance.new("Folder")
	scenery.Name = "DemoScenery"

	-- Asphalt (top surface at origin.Y), barriers, invisible walls, edge lines.
	local segment = 500
	for z = 0, length - 1, segment do
		local segLength = math.min(segment, length - z)
		local centre = origin + forward * (z + segLength / 2)
		part(scenery, "Asphalt", Vector3.new(roadWidth, 1, segLength), centre - Vector3.new(0, 0.5, 0), Color3.fromRGB(48, 48, 52), Enum.Material.Asphalt)
		for _, side in { -1, 1 } do
			local x = side * (roadWidth / 2 + 1)
			part(scenery, "Barrier", Vector3.new(2, 3, segLength), centre + Vector3.new(x, 1.5, 0), Color3.fromRGB(170, 170, 165), Enum.Material.Concrete)
			local wall = part(scenery, "InvisibleWall", Vector3.new(2, 40, segLength), centre + Vector3.new(x, 20, 0), Color3.new(1, 1, 1))
			wall.Transparency = 1
			local edge = part(scenery, "EdgeLine", Vector3.new(0.6, 0.05, segLength), centre + Vector3.new(side * lanesWidth / 2, 0.03, 0), if side < 0 then Color3.fromRGB(240, 200, 40) else Color3.new(1, 1, 1))
			edge.CanCollide = false
		end
	end

	-- Dashed lane dividers.
	for i = 1, demo.Lanes - 1 do
		local x = -lanesWidth / 2 + i * laneWidth
		for z = 10, length - 10, 40 do
			local dash = part(scenery, "Dash", Vector3.new(0.5, 0.05, 12), origin + forward * z + Vector3.new(x, 0.03, 0), Color3.new(1, 1, 1))
			dash.CanCollide = false
		end
	end

	-- Lane waypoints. Driving toward -Z, the leftmost lane (Lane1) is on the -X side.
	for i = 1, demo.Lanes do
		local lane = Instance.new("Folder")
		lane.Name = "Lane" .. i
		local x = -lanesWidth / 2 + (i - 0.5) * laneWidth
		local index = 1
		for z = 0, length, 100 do
			local waypoint = part(lane, tostring(index), Vector3.new(1, 1, 1), origin + forward * z + Vector3.new(x, 0.5, 0), Color3.fromRGB(0, 255, 120))
			waypoint.CanCollide = false
			waypoint.Transparency = 0.5
			index += 1
		end
		lane.Parent = road
	end

	gantry(scenery, "Start", origin + forward * Config.Commute.StartOffset, roadWidth, "ON-RAMP ➜ CLOCK IN ⏱️", Color3.fromRGB(20, 110, 60))
	gantry(scenery, "Finish", origin + forward * (length - Config.Commute.FinishOffset), roadWidth, "EXIT 42 • WORK 🏢", Color3.fromRGB(30, 80, 170))
	marker(root, "StartLine", origin + forward * Config.Commute.StartOffset, roadWidth)
	marker(root, "FinishLine", origin + forward * (length - Config.Commute.FinishOffset), roadWidth)

	road.Parent = roads
	roads.Parent = root
	scenery.Parent = root
	root.Parent = workspace
	print(string.format(
		"[RoadRage] Built the demo highway at %s. Set Config.Demo.BuildIfMissing = false once your own roads are set up.",
		tostring(origin)
	))
	return true
end

return DemoMapBuilder
