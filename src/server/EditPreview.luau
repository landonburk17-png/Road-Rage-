--[[
	EditPreview: puts a copy of the jam map in the place while you're editing in Studio, so Edit
	mode shows the roads, downtown and scenery the game builds, not an empty world.

	The real map is built by scripts when the game starts (DemoMapBuilder, then WorldBuilder), so
	without this Studio's editor only shows what's saved in the place. The preview is built by the
	same code and saved as Workspace.RoadRageEditPreview (plus the Terrain it painted). When the
	game starts, Main.server calls EditPreview.clear() before anything else, so play always builds
	a fresh map from the current code and the preview never doubles up with it.

	Refresh it after the roads or scenery change: paste this into Studio's command bar (Edit mode),
	then save the place:
	    require(game.ServerScriptService.RoadRageServer.EditPreview).build()
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local EditPreview = {}

local PREVIEW_NAME = "RoadRageEditPreview"
-- Set on the preview when it painted the Terrain, so clear() knows the terrain is ours to wipe
-- (the place had none of its own when this was written; a place with hand-made terrain never
-- gets this attribute because build() refuses to paint over it).
local TERRAIN_ATTRIBUTE = "PaintedTerrain"

-- Removes the preview (and the terrain it painted). Safe to call when there is none.
function EditPreview.clear()
	local preview = workspace:FindFirstChild(PREVIEW_NAME)
	if not preview then
		return
	end
	local paintedTerrain = preview:GetAttribute(TERRAIN_ATTRIBUTE) == true
	preview:Destroy()
	if paintedTerrain then
		workspace.Terrain:Clear()
	end
end

-- Builds the preview. Edit mode only.
function EditPreview.build(): string
	assert(not RunService:IsRunning(), "EditPreview.build is for Edit mode; the game builds its own map when it runs")
	local Config = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))
	local rootName = Config.Map.RootFolderName
	if workspace:FindFirstChild(rootName) then
		return "Workspace." .. rootName .. " is saved in the place already, so the editor shows that map; no preview needed"
	end

	EditPreview.clear()
	local terrainWasEmpty = workspace.Terrain:CountCells() == 0

	-- Fresh copies of the builders: modules required from the command bar stay cached between runs,
	-- and RoadNetwork only loads the roads once.
	local services = script.Parent:WaitForChild("Services"):Clone()
	local DemoMapBuilder = require(services:WaitForChild("DemoMapBuilder")) :: any
	local RoadNetwork = require(services:WaitForChild("RoadNetwork")) :: any
	local WorldBuilder = require(services:WaitForChild("WorldBuilder")) :: any

	local built = DemoMapBuilder.buildIfMissing()
	local root = workspace:FindFirstChild(rootName)
	if not built or not root then
		services:Destroy()
		return "Nothing built (Config.Demo.BuildIfMissing is off?)"
	end
	RoadNetwork.load()
	if Config.World.Enabled and Config.World.Scenery and terrainWasEmpty then
		local data = Instance.new("Folder") -- stands in for ReplicatedStorage.RoadRageWorld
		local ok, err = pcall(WorldBuilder.build, data)
		if not ok then
			warn("[RoadRage] Edit preview: scenery failed: " .. tostring(err))
		end
		data:Destroy()
	end
	services:Destroy()

	root.Name = PREVIEW_NAME
	root:SetAttribute(TERRAIN_ATTRIBUTE, terrainWasEmpty and workspace.Terrain:CountCells() > 0)

	-- Open the editor on an overview of the whole map, from above its south-east corner.
	local roads = root:FindFirstChild(Config.Map.RoadsFolderName)
	local low, high = nil, nil
	for _, waypoint in (if roads then roads:GetDescendants() else {}) do
		if waypoint:IsA("BasePart") then
			low = if low then low:Min(waypoint.Position) else waypoint.Position
			high = if high then high:Max(waypoint.Position) else waypoint.Position
		end
	end
	if low and high then
		local centre = (low + high) / 2
		local span = math.max(high.X - low.X, high.Z - low.Z)
		workspace.CurrentCamera.CFrame = CFrame.lookAt(centre + Vector3.new(0.35, 0.3, 0.6) * span, centre)
	end

	return string.format("Edit preview built: %d parts. Save the place to keep it.", #root:GetDescendants())
end

return EditPreview
