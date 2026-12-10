--[[
	VehicleService: finds the car a player is driving and moves cars around safely.

	Works with most Roblox car kits: the driver sits in a VehicleSeat somewhere inside the car
	Model. If your kit uses a plain Seat for the driver, see Config.Vehicle.AcceptPlainSeats.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local CarRig = require(script.Parent:WaitForChild("CarRig"))

local VehicleService = {}

local lastTeleport = setmetatable({}, { __mode = "k" }) -- [Player] = os.clock() of our last placeOnLane
local lastRelocation = setmetatable({}, { __mode = "k" }) -- [Player] = os.clock() of our last one that moved them somewhere else

-- The outermost Model containing `inst`, stopping below Workspace and folders.
local function carModelFor(inst: Instance): Model?
	local model = inst:FindFirstAncestorWhichIsA("Model")
	if not model then
		return nil
	end
	while model.Parent and model.Parent ~= workspace and model.Parent:IsA("Model") do
		model = model.Parent
	end
	return model
end

local function driverSeat(player: Player): BasePart?
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local seat = humanoid and humanoid.SeatPart
	if not seat then
		return nil
	end
	if seat:IsA("VehicleSeat") then
		return seat
	end
	if Config.Vehicle.AcceptPlainSeats and seat:GetAttribute("RoadRageDriverSeat") then
		return seat
	end
	return nil
end

-- Returns (carModel, rootPart, seat) for the car the player is driving, or nil.
function VehicleService.getVehicle(player: Player): (Model?, BasePart?, BasePart?)
	local seat = driverSeat(player)
	if not seat then
		return nil, nil, nil
	end
	local model = carModelFor(seat)
	if not model or model == player.Character then
		return nil, nil, nil
	end
	return model, model.PrimaryPart or seat, seat
end

-- Ride along (RideService): a passenger sits in a friend's car, not in a VehicleSeat of their own,
-- so getVehicle(passenger) is nil on purpose. Everything about *controlling* a car (driving, Drive
-- Away, Auto Drive, placing, being a sabotage target, matchmaking) keeps using getVehicle, so only
-- the driver can do it. Social things (quick chat, neighbours, honks) use getPresence instead.
local rideResolver: ((Player) -> Player?)? = nil

function VehicleService.setRideResolver(resolver: (Player) -> Player?)
	rideResolver = resolver
end

-- The driver whose car this player is riding in, or nil.
function VehicleService.getRideDriver(player: Player): Player?
	return if rideResolver then rideResolver(player) else nil
end

-- The car this player is physically in: their own, or the friend's car they ride in.
-- Returns (carModel, rootPart, the car's driver seat) like getVehicle.
function VehicleService.getPresence(player: Player): (Model?, BasePart?, BasePart?)
	local model, root, seat = VehicleService.getVehicle(player)
	if model then
		return model, root, seat
	end
	local driver = VehicleService.getRideDriver(player)
	if driver and driver ~= player then
		return VehicleService.getVehicle(driver)
	end
	return nil, nil, nil
end

-- Rough bumper-to-bumper length of a car (cached on the model as an attribute).
function VehicleService.getLength(model: Model): number
	local cached = model:GetAttribute("RoadRageLength")
	if typeof(cached) == "number" then
		return cached
	end
	local _, size = model:GetBoundingBox()
	local length = math.clamp(math.max(size.X, size.Z), 8, 60)
	model:SetAttribute("RoadRageLength", length)
	return length
end

local function yaw(direction: Vector3): number
	return math.atan2(-direction.X, -direction.Z)
end

-- Teleports the player's car onto a lane CFrame (from LaneMath.cframeAt), facing down the road.
-- Works for any car rig: turns around the bounding-box centre and keeps the car upright.
-- `inPlace`: only putting the car back on its lane where it already is (an unstick), not moving it on.
function VehicleService.placeOnLane(player: Player, laneCFrame: CFrame, inPlace: boolean?): boolean
	local model, _, seat = VehicleService.getVehicle(player)
	if not model or not seat then
		return false
	end
	local pivot = model:GetPivot()
	local boxCFrame, boxSize = model:GetBoundingBox()
	local turn = CFrame.Angles(0, yaw(laneCFrame.LookVector) - yaw(seat.CFrame.LookVector), 0)
	local target = laneCFrame.Position + Vector3.new(0, boxSize.Y / 2 + 0.75, 0)
	local pivotFromCentre = CFrame.new(boxCFrame.Position):Inverse() * pivot
	model:PivotTo(CFrame.new(target) * turn * pivotFromCentre)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.AssemblyLinearVelocity = Vector3.zero
			part.AssemblyAngularVelocity = Vector3.zero
		end
	end
	lastTeleport[player] = os.clock()
	if not inPlace then
		lastRelocation[player] = lastTeleport[player]
	end
	-- If the driver's client owns the car's physics, it zeroes momentum on its side too.
	Remotes.event("Effect"):FireClient(player, "Teleported", {})
	return true
end

-- Seconds since the server last teleported this player's car (math.huge if never).
-- Lets anti-cheat checks tell our own teleports apart from an exploiter's.
function VehicleService.secondsSinceTeleport(player: Player): number
	local at = lastTeleport[player]
	return if at then os.clock() - at else math.huge
end

-- The same, counting only teleports that moved the car somewhere else (a shuffle, a Helicopter, a
-- send-back), not an unstick that put it back where it was. CityService: those reset a side run.
function VehicleService.secondsSinceRelocation(player: Player): number
	local at = lastRelocation[player]
	return if at then os.clock() - at else math.huge
end

--------------------------------------------------------------------------------------------------
-- Server-simulated cars
-- Some games (Road_Rage_V2 included) simulate player cars on the server. Velocity changes made
-- on a client are ignored for those, so pushes, spins and speed caps have to happen here.
--------------------------------------------------------------------------------------------------

function VehicleService.isServerOwned(root: BasePart): boolean
	local ok, owner = pcall(function()
		return root:GetNetworkOwner()
	end)
	return ok and owner == nil
end

local caps = {} -- [Player] = { maxSpeed, untilTime }
local pushes = {} -- [Player] = { perSecond, untilTime }
local pauseCount = setmetatable({}, { __mode = "k" }) -- [Constraint] = active pauses
local physicsLoop = nil

-- Other arcade rigs hold their speed with VectorForce/LinearVelocity and their heading with
-- AngularVelocity. Pause those briefly so a push or spin isn't instantly cancelled out.
-- (Not used for Road_Rage_V2's own cars: CarRig takes boosts and spins as inputs instead.)
local function pauseConstraints(model: Model, classNames: { string }, duration: number)
	local paused = {}
	for _, inst in model:GetDescendants() do
		if inst:IsA("Constraint") and table.find(classNames, inst.ClassName) and (inst.Enabled or pauseCount[inst]) then
			pauseCount[inst] = (pauseCount[inst] or 0) + 1
			inst.Enabled = false
			table.insert(paused, inst)
		end
	end
	task.delay(duration, function()
		for _, inst in paused do
			local remaining = (pauseCount[inst] or 1) - 1
			pauseCount[inst] = if remaining > 0 then remaining else nil
			if remaining <= 0 and inst.Parent then
				inst.Enabled = true
			end
		end
	end)
end

local function ensurePhysicsLoop()
	if physicsLoop then
		return
	end
	physicsLoop = RunService.Heartbeat:Connect(function(dt)
		local now = os.clock()
		for player, push in pushes do
			local _, root, seat = VehicleService.getVehicle(player)
			if now >= push.untilTime or not root or not seat then
				pushes[player] = nil
			else
				root.AssemblyLinearVelocity += seat.CFrame.LookVector * (push.perSecond * dt)
			end
		end
		for player, cap in caps do
			local _, root = VehicleService.getVehicle(player)
			if now >= cap.untilTime or not root then
				caps[player] = nil
			else
				local velocity = root.AssemblyLinearVelocity
				local flat = Vector3.new(velocity.X, 0, velocity.Z)
				if flat.Magnitude > cap.maxSpeed then
					local capped = flat.Unit * cap.maxSpeed
					root.AssemblyLinearVelocity = Vector3.new(capped.X, velocity.Y, capped.Z)
				end
			end
		end
	end)
end

-- Applies a physics effect to a server-simulated car: "spin" | "wipeout" | "speedCap" | "push" |
-- "launch". "wipeout" (the 🛢️ Oil Slick) is a spin with no grip: params { duration, kick, forward,
-- hop, drag, wobble }; a car that isn't on the CarRig gets the plain spin.
-- Returns false and does nothing when the driver's client owns the car (EffectsController
-- handles those cars).
function VehicleService.applyServerPhysics(player: Player, kind: string, params): boolean
	local model, root, seat = VehicleService.getVehicle(player)
	if not model or not root or not seat or not VehicleService.isServerOwned(root) then
		return false
	end
	params = params or {}
	local now = os.clock()
	-- Road_Rage_V2's own cars (CarRig): boosts and spins are inputs to the rig, so the engine keeps
	-- running. Pausing its drive force cut the engine for the whole of Rage Mode (audit H1).
	if CarRig.get(root) then
		if kind == "push" then
			return CarRig.boost(root, params.boost or 90, params.duration or 1.6)
		elseif kind == "spin" then
			root.AssemblyLinearVelocity *= 0.6
			local yawRate = Config.CarRig.SpinYaw * (if math.random() < 0.5 then -1 else 1)
			return CarRig.spin(root, params.spinDuration or 1.2, yawRate)
		elseif kind == "wipeout" then
			local side = if math.random() < 0.5 then -1 else 1
			local look = root.CFrame.LookVector
			local forward = Vector3.new(look.X, 0, look.Z)
			forward = if forward.Magnitude > 0.01 then forward.Unit else Vector3.new(0, 0, -1)
			local right = forward:Cross(Vector3.yAxis)
			local kick = right * (side * (params.kick or 16)) + forward * (params.forward or 5) + Vector3.yAxis * (params.hop or 9)
			-- It spins toward the side it was shoved to.
			local yawRate = (Config.CarRig.WipeoutYaw or Config.CarRig.SpinYaw) * -side
			return CarRig.wipeout(root, params.duration or 2.8, yawRate, kick, { drag = params.drag, wobble = params.wobble })
		elseif kind == "speedCap" and (params.maxSpeed or 30) <= 5 then
			-- EMP (a near-stop): the rig brakes instead of fighting a velocity clamp every frame.
			return CarRig.brake(root, params.duration or 4)
		end
	end
	if kind == "wipeout" then
		kind = "spin"
		params = { spinDuration = params.duration or 2.8 }
	end
	if kind == "spin" then
		pauseConstraints(model, { "AngularVelocity" }, params.spinDuration or 1.2)
		root.AssemblyLinearVelocity *= 0.6
		root.AssemblyAngularVelocity = Vector3.new(0, if math.random() < 0.5 then -8 else 8, 0)
	elseif kind == "speedCap" then
		caps[player] = { maxSpeed = params.maxSpeed or 30, untilTime = now + (params.duration or 8) }
	elseif kind == "push" then
		local duration = params.duration or 1.6
		pauseConstraints(model, { "VectorForce", "LinearVelocity" }, duration)
		pushes[player] = { perSecond = (params.boost or 90) / duration, untilTime = now + duration }
	elseif kind == "launch" then
		-- Same kick as Road_Rage_V2's old CHAOS Launch: an instant upward change in speed.
		root:ApplyImpulse(Vector3.new(0, root.AssemblyMass * (params.launchSpeed or 75), 0))
		return true
	else
		return false
	end
	ensurePhysicsLoop()
	return true
end

return VehicleService
