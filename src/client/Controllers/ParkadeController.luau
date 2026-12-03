--[[
	ParkadeController: lifts a parking garage's exit arm when a car leaves it.

	ParkadeService stamps each garage model (tag RoadRageGarage, built by WorldVenues) with LastOut,
	the server time its last car set off. That one attribute is all that crosses the network: each
	device swings the arm named "ArmOut" up about its pivot (the builder put the pivot at the post
	and left LiftSign, the way "up" turns), holds it for Config.City.Garages.ArmSeconds, and lets
	it down again. The arm is anchored scenery nothing collides with, so moving it here is safe.

	Only garages within Config.World.AnimateRadius of the camera move, like the rest of the world's
	animation. No input, no remotes.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local Parkade = {}

local G = Config.City.Garages
local TAG = "RoadRageGarage" -- WorldKit.Tags.Garage (server-side module, so the name is repeated here)
local LIFT_ANGLE = math.rad(80)
local SWING_SECONDS = 0.6 -- up, and the same down
local STALE_SECONDS = 3 -- a LastOut older than this (a garage streamed in late) isn't worth a lift

-- [arm] = { rest (pivot when down), sign, startedAt (os.clock) }
local lifting: { [BasePart]: { rest: CFrame, sign: number, startedAt: number } } = {}
local rest: { [BasePart]: CFrame } = {} -- every arm's pivot when down, noted before it first moves
local connection: RBXScriptConnection? = nil

local function step()
	local now = os.clock()
	local any = false
	for arm, lift in lifting do
		local t = now - lift.startedAt
		local total = SWING_SECONDS * 2 + G.ArmSeconds
		if not arm.Parent or t >= total then
			if arm.Parent then
				arm:PivotTo(lift.rest)
			end
			lifting[arm] = nil
			continue
		end
		any = true
		local up = math.min(t / SWING_SECONDS, (total - t) / SWING_SECONDS, 1)
		local eased = up * up * (3 - 2 * up)
		arm:PivotTo(lift.rest * CFrame.Angles(0, 0, lift.sign * LIFT_ANGLE * eased))
	end
	if not any and connection then
		connection:Disconnect()
		connection = nil
	end
end

local function lift(model: Instance)
	local arm = model:FindFirstChild("ArmOut")
	if not (arm and arm:IsA("BasePart")) then
		return
	end
	local camera = workspace.CurrentCamera
	if not camera or (arm.Position - camera.CFrame.Position).Magnitude > Config.World.AnimateRadius then
		return
	end
	local lastOut = model:GetAttribute("LastOut")
	if typeof(lastOut) ~= "number" or workspace:GetServerTimeNow() - lastOut > STALE_SECONDS then
		return
	end
	local current = lifting[arm]
	if current then
		-- Already up for the car before: keep it up for this one too.
		-- (Mid-swing either way, it carries on from the height it is at.)
		local t = os.clock() - current.startedAt
		local total = SWING_SECONDS * 2 + G.ArmSeconds
		current.startedAt = os.clock() - math.min(t, total - t, SWING_SECONDS)
		return
	end
	rest[arm] = rest[arm] or arm:GetPivot()
	local sign = arm:GetAttribute("LiftSign")
	lifting[arm] = { rest = rest[arm], sign = if typeof(sign) == "number" then sign else 1, startedAt = os.clock() }
	if not connection then
		connection = RunService.Heartbeat:Connect(step)
	end
end

local function watch(model: Instance)
	model:GetAttributeChangedSignal("LastOut"):Connect(function()
		lift(model)
	end)
end

function Parkade.start(_controllers)
	if not G.Enabled then
		return
	end
	for _, model in CollectionService:GetTagged(TAG) do
		watch(model)
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(watch)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(function(model)
		local arm = model:FindFirstChild("ArmOut")
		if arm then
			lifting[arm] = nil
			rest[arm] = nil
		end
	end)
end

return Parkade
