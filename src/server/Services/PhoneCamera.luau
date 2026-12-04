--[[
	PhoneCamera: the server's half of the 📷 Camera app (a helper PhoneService requires; not in
	Main.server's ORDER). When a phone asks for a snap (PhoneAction "snap"), this measures the cars
	around the player on the server and hands shared/PhoneSnap.capture what it found, so a snap is
	the server's own record of the moment. Nothing the client sends is a position: only which mode,
	aim, zoom and filter it picked (PhoneSnap.validChoice).

	What it reads (read only): the car the player is in (VehicleService.getPresence: their own, or
	the friend's car they ride in), every other player's car (getVehicle), the NPC cars in
	Workspace.RoadRage.TrafficCars (their "Personality" attribute picks the body and paint). It never
	moves anything.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local PhoneSnap = require(Shared:WaitForChild("PhoneSnap"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local CAM = Config.PhoneCamera

local PhoneCamera = {}

-- Anything further than this from the car can't be in any zoom's frame.
local function reach(): number
	local far = 0
	for _, zoom in CAM.Zooms do
		far = math.max(far, zoom.range)
	end
	return far + 20
end

--[[
	The snap for `player`: PhoneSnap.capture's { actors, roles, x } or nil, reason (a PhoneSnap.Text
	key). playerActor / npcActor are PhoneService's own actor builders, so a snap's actors look
	exactly like every other post's.
]]
function PhoneCamera.capture(player: Player, choice, playerActor, npcActor)
	if LobbyService.isInLobby(player) then
		return nil, "lobby"
	end
	local _, root = VehicleService.getPresence(player)
	if not root then
		return nil, "noCar"
	end
	local ref = root.CFrame
	local origin = ref.Position
	local far = reach()

	-- Riding with a friend: the car in the picture is theirs.
	local driver = nil
	if not VehicleService.getVehicle(player) then
		driver = VehicleService.getRideDriver(player)
	end
	local me = playerActor(player)
	local carActor = if driver then playerActor(driver) else me

	local candidates = {}
	for _, other in Players:GetPlayers() do
		if other ~= player and other ~= driver then
			local _, otherRoot = VehicleService.getVehicle(other)
			if otherRoot and (otherRoot.Position - origin).Magnitude <= far then
				table.insert(candidates, { cf = otherRoot.CFrame, actor = playerActor(other) })
			end
		end
	end
	local folder = workspace:FindFirstChild(Config.Map.RootFolderName)
	local traffic = folder and folder:FindFirstChild("TrafficCars")
	if traffic then
		for _, model in traffic:GetChildren() do
			local id = model:IsA("Model") and model:GetAttribute("Personality")
			if typeof(id) == "string" and DriverPersonalities.ById[id] then
				local pivot = model:GetPivot()
				if (pivot.Position - origin).Magnitude <= far then
					table.insert(candidates, { cf = pivot, actor = npcActor(id) })
				end
			end
		end
	end

	local ok, spec = pcall(PhoneSnap.capture, ref, me, carActor, candidates, choice)
	if not ok or type(spec) ~= "table" then
		warn("[RoadRage] PhoneCamera: a snap failed: " .. tostring(spec))
		return nil, "failed"
	end
	return spec
end

return PhoneCamera
