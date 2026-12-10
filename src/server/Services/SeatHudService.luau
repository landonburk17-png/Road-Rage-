--[[
	SeatHudService: hides Roblox's built-in VehicleSeat speedometer.

	Every VehicleSeat has HeadsUpDisplay = true by default, which makes Roblox draw its own speed
	and throttle readout at the bottom of the screen for whoever sits in it. The host script's
	cars (workspace.RageCars) make their seat with Instance.new("VehicleSeat") and never turn it
	off, so players saw that grey bar under our HUD. Rather than edit the host script, this turns
	HeadsUpDisplay off on every VehicleSeat already in Workspace and on each one as it appears.
	The property replicates, so setting it on the server hides it for everyone.

	Switch: Config.Vehicle.HideSeatHud (false brings Roblox's readout back).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local SeatHudService = {}

local function hide(inst: Instance)
	if inst:IsA("VehicleSeat") then
		inst.HeadsUpDisplay = false
	end
end

-- Connected in init(), not start(), so it is listening before the first player's car spawns.
function SeatHudService.init()
	if not Config.Vehicle.HideSeatHud then
		return
	end
	workspace.DescendantAdded:Connect(hide)
	for _, inst in workspace:GetDescendants() do
		hide(inst)
	end
end

return SeatHudService
