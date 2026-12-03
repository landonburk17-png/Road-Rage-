--[[
	ParkadeService: sends NPC cars out of the parking garages (numbers: Config.City.Garages).
	Named Parkade because GarageService is car collecting.

	Pillar: traffic is the villain. The 10-second clip: you crawl past On-ramp S, the boom arm of
	PARK & HONK lifts, and one more car rolls out of the dark, turns onto the street and joins the
	queue for the ramp you are stuck beside.

	What it does:
	  - WorldVenues builds each garage with a marker part (tag RoadRageGarageDoor) at its OUT
	    door. Once the world is built, every marker under Workspace.RoadRage.World is registered
	    with TrafficService.addDoor (the Edit preview's copy carries the same tags, so anything
	    outside the live world folder is ignored).
	  - Every second, a door whose time has come asks TrafficService.spawnFromDoor for a car.
	    TrafficService decides whether one may leave (budgets, a free stretch of lane, no player
	    near) and drives it; this service only keeps the rhythm.
	  - A car that leaves stamps the garage model's LastOut with the server time. That attribute is
	    the only thing clients get: ParkadeController lifts the boom arm from it on each device.
	  - The kerb: downtown sidewalks are solid and NPC cars are steered at lane height, so a car
	    would snag on the kerb in front of the door. The sidewalk parts in each driveway go into
	    Kit.garageGroup(): NPC cars pass through them, players still collide.

	Rules it keeps: cars only ever come out onto a downtown street lane (addDoor refuses anything
	else), there are no remotes and no client input, and with Garages.Enabled = false or no door
	registered, downtown traffic is exactly what it was.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local Services = script.Parent
local TrafficService = require(Services:WaitForChild("TrafficService"))
local Kit = require(Services:WaitForChild("WorldKit"))

local ParkadeService = {}

local G = Config.City.Garages
local TICK = 1 -- seconds between looks at the doors
local BUILT_TIMEOUT = 600 -- seconds to wait for the scenery before giving up on garages (the build shares the server's frames, so a busy start is slow)
-- The driveway in front of a door: the strip a leaving car crosses before it is on the asphalt.
local DRIVEWAY_WIDTH = 16
local DRIVEWAY_LENGTH = 26 -- the front wall to the middle of the street (TrafficService.addDoor probes this far)
local DRIVEWAY_HEIGHT = 6

local rng = Random.new()
local doors = {} -- { { id, part, model, nextAt } }

local function interval(): number
	return rng:NextNumber(G.Interval[1], G.Interval[2])
end

-- Waits for WorldService to finish the scenery (the garages are built in it). False if it never does.
local function worldBuilt(): boolean
	local data = ReplicatedStorage:WaitForChild("RoadRageWorld", BUILT_TIMEOUT)
	if not data then
		return false
	end
	local waited = 0
	while data:GetAttribute("Built") ~= true do
		if waited >= BUILT_TIMEOUT then
			return false
		end
		waited += task.wait(0.5)
	end
	return true
end

-- Lets NPC cars through the kerb in front of a door, and says so if anything else is in the way
-- (a garage planned on top of a lamp post would otherwise just look like cars getting stuck).
local function openDriveway(root: Instance, door: BasePart, model: Instance, group: string)
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = { root }
	-- From just under the sidewalk's top (the door stands at that height) upward: the street's
	-- asphalt, lower down, stays out of it.
	local size = Vector3.new(DRIVEWAY_WIDTH, DRIVEWAY_HEIGHT, DRIVEWAY_LENGTH)
	local centre = door.CFrame * CFrame.new(0, DRIVEWAY_HEIGHT / 2 - 0.3, -DRIVEWAY_LENGTH / 2)
	local blocked = nil
	for _, part in workspace:GetPartBoundsInBox(centre, size, params) do
		if part:IsDescendantOf(model) then
			continue
		end
		if part.Name == "Sidewalk" then
			part.CollisionGroup = group
		elseif part.Anchored and part.CanCollide and part.CollisionGroup ~= group then
			blocked = blocked or part
		end
	end
	if blocked then
		warn(string.format("[RoadRage] Parkade: %s stands in the driveway of %s", blocked:GetFullName(), model.Name))
	end
end

function ParkadeService.init()
	-- Registered before anything is built or spawned, so the group exists whichever comes first.
	Kit.garageGroup()
end

function ParkadeService.start()
	if not G.Enabled then
		return -- garages are scenery only
	end
	local W = Config.World
	if not (W.Enabled and W.Scenery and W.Plan.Enabled) then
		return -- no scenery is built, so there are no garages to wait for
	end
	-- (The "Garage doors" section of TrafficService. Without it there is nothing to feed.)
	if not (TrafficService.addDoor and TrafficService.spawnFromDoor and TrafficService.setDowntownReserve) then
		return
	end
	if not worldBuilt() then
		-- Said out loud: silent, this looks exactly like "the garages are there but no car ever leaves".
		warn("[RoadRage] Parkade: the scenery never finished building, so the garages feed no cars")
		return
	end
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local world = root and root:FindFirstChild("World")
	if not world then
		return
	end
	local group = Kit.garageGroup()
	local now = os.clock()
	for _, part in CollectionService:GetTagged(Kit.Tags.GarageDoor) do
		if part:IsA("BasePart") and part:IsDescendantOf(world) then
			local model = part:FindFirstAncestorWhichIsA("Model") or part
			local id = model:GetAttribute("PlanId")
			if typeof(id) ~= "string" then
				id = "Garage" .. (#doors + 1)
			end
			if TrafficService.addDoor(id, part.CFrame) then
				openDriveway(root, part, model, group)
				-- Staggered, so two garages don't keep time with each other.
				table.insert(doors, { id = id, part = part, model = model, nextAt = now + interval() * rng:NextNumber(0.3, 1) })
			end
		end
	end
	if #doors == 0 then
		return
	end
	-- Garage cars take the place of some of downtown's mid-street pop-ins rather than adding to them.
	TrafficService.setDowntownReserve(G.Reserve)

	while true do
		task.wait(TICK)
		now = os.clock()
		for _, door in doors do
			if now >= door.nextAt then
				-- Refused or not, the next try is a whole interval away: a door that retried every
				-- second would empty the garage the moment the street cleared.
				door.nextAt = now + interval()
				if door.part.Parent and TrafficService.spawnFromDoor(door.id) then
					door.model:SetAttribute("LastOut", workspace:GetServerTimeNow())
				end
			end
		end
	end
end

return ParkadeService
