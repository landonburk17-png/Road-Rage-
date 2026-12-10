--[[
	CarRig: the driving physics for Road_Rage_V2's server-simulated arcade cars.

	The host script (ServerScriptService.RoadRage) builds the car's chassis and bodywork, calls
	CarRig.attach once, then CarRig.step every Heartbeat with the driver's input. Everything else that
	moves a player car goes through here too, so nothing ever has to switch the engine off:
	  - Rage Mode, Drive Away and Nitro: CarRig.boost raises the car's top speed for a while.
	  - Sabotage and CHAOS spins: CarRig.spin.
	  - Auto Drive: CarRig.setAutopilot (a target speed and yaw rate, refreshed every step).

	Why it's built this way (the 2026-12-01 audit measured the old rig):
	  - Ground is 5 rays (4 corners + centre) along the car's own down axis, and anything solid counts,
	    NPC roofs included. The old single centre ray switched the engine off whenever the middle of
	    the car hung over an NPC or a gap, which left cars beached on NPCs with W doing nothing.
	  - The chassis box doesn't collide. The car touches the world through a hull raised RollerRadius
	    off the road and two frictionless rollers (cylinders across the car) at the nose and tail, so a
	    seam, a lip or a curb meets a rounded edge instead of a flat wall.
	  - Nothing holds the car level. On the ground a soft torque follows the slope under the rays; only
	    in the air does it turn the car back upright. The old 3-axis leveller kept the car flat on
	    ramps, riding on its front edge.
	  - Drive force acts along the ground plane, and gravity along the slope is cancelled up to
	    HoldSlope, so the car climbs ramps and doesn't roll back when it stops on one.
	  - Grip is done here (LateralGrip), not by chassis friction, so top speed is the car's real spec.
	  - A car that ends up off the ground and stopped, or resting only on other cars, is handed to the
	    stuck handler (TrafficService puts it back on its lane).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))

local RC = Config.CarRig

local CarRig = {}

local rigs = setmetatable({}, { __mode = "k" }) -- [chassis BasePart] = rig
local stuckHandler: ((Model) -> ())? = nil

local MIN_GROUND_Y = math.cos(math.rad(RC.MaxGroundSlope))
local HOLD_Y = math.cos(math.rad(RC.HoldSlope))

-- NPC traffic and other players' cars count as ground (you can drive off them), but resting only on
-- cars for long means you're beached on one.
local function isCarPart(inst: Instance): boolean
	return inst:FindFirstAncestor("TrafficCars") ~= nil or inst:FindFirstAncestor("RageCars") ~= nil
end

local function clampMagnitude(v: Vector3, max: number): Vector3
	local m = v.Magnitude
	return if m > max then v * (max / m) else v
end

-- Turns the host's chassis box into a drivable car. Call after the bodywork is welded on.
-- The chassis keeps all the mass; the colliders added here are massless.
function CarRig.attach(model: Model, root: BasePart)
	local size = root.Size
	local w, h, l = size.X, size.Y, size.Z
	local r = math.min(RC.RollerRadius, h / 2, l / 4)
	local slick = PhysicalProperties.new(1, 0, 0, 100, 1)
	local colliders = {}
	local function collider(name: string, shape: Enum.PartType, partSize: Vector3, offset: CFrame)
		local p = Instance.new("Part")
		p.Name = name
		p.Shape = shape
		p.Size = partSize
		p.CFrame = root.CFrame * offset
		p.Transparency = 1
		p.CastShadow = false
		p.Massless = true
		p.CustomPhysicalProperties = slick
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		local weld = Instance.new("WeldConstraint")
		weld.Part0, weld.Part1, weld.Parent = root, p, p
		p.Parent = model
		table.insert(colliders, p)
	end
	-- What other cars and walls hit: the chassis box with its bottom r raised off the road...
	collider("Hull", Enum.PartType.Block, Vector3.new(w, h - r, l), CFrame.new(0, r / 2, 0))
	-- ...and below that, a rounded nose and tail (a cylinder's axis is its X, so it lies across the car).
	collider("NoseRoller", Enum.PartType.Cylinder, Vector3.new(w - 0.1, r * 2, r * 2), CFrame.new(0, -h / 2 + r, -(l / 2 - r)))
	collider("TailRoller", Enum.PartType.Cylinder, Vector3.new(w - 0.1, r * 2, r * 2), CFrame.new(0, -h / 2 + r, l / 2 - r))
	root.CanCollide = false

	local attachment = Instance.new("Attachment")
	attachment.Name = "CarRig"
	attachment.Parent = root
	local force = Instance.new("VectorForce")
	force.Name = "Drive"
	force.Attachment0 = attachment
	force.RelativeTo = Enum.ActuatorRelativeTo.World
	force.ApplyAtCenterOfMass = true
	force.Force = Vector3.zero
	force.Parent = root
	local torque = Instance.new("Torque")
	torque.Name = "Steer"
	torque.Attachment0 = attachment
	torque.RelativeTo = Enum.ActuatorRelativeTo.World
	torque.Torque = Vector3.zero
	torque.Parent = root

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { model }
	params.RespectCanCollide = true

	local px, pz = math.max(w / 2 - 0.3, 0), l / 2 - r
	local m = root:GetMass()
	local rig = {
		model = model,
		root = root,
		force = force,
		torque = torque,
		colliders = colliders,
		params = params,
		halfHeight = h / 2,
		-- Solid box inertia of the chassis (the only part with mass), per local axis.
		inertia = Vector3.new(m * (h * h + l * l) / 12, m * (w * w + l * l) / 12, m * (w * w + h * h) / 12),
		probes = {
			Vector3.zero,
			Vector3.new(px, 0, pz),
			Vector3.new(-px, 0, pz),
			Vector3.new(px, 0, -pz),
			Vector3.new(-px, 0, -pz),
		},
		grounded = false,
		boostUntil = 0,
		boostSpeed = 0,
		spinUntil = 0,
		spinYaw = 0,
		autoUntil = 0,
		autoSpeed = 0,
		autoYaw = 0,
		autoMinSteer = 0,
		stuckSince = nil,
		nextUnstick = 0,
	}
	rigs[root] = rig
	return rig
end

function CarRig.get(root: BasePart?)
	return if root then rigs[root] else nil
end

-- The parts that touch the world (for the host's crash damage).
function CarRig.colliders(root: BasePart): { BasePart }
	local rig = rigs[root]
	return if rig then rig.colliders else {}
end

-- One Heartbeat of driving. throttle and steer are -1..1 (steer +1 = right), topSpeed in studs/s,
-- braked = CHAOS Brake / EMP (stop, unless a boost is running).
function CarRig.step(root: BasePart, throttle: number, steer: number, topSpeed: number, braked: boolean?)
	local rig = rigs[root]
	if not rig then
		return
	end
	local now = os.clock()
	local cf = root.CFrame
	local up = cf.UpVector
	local v = root.AssemblyLinearVelocity
	local spin = root.AssemblyAngularVelocity

	-- Ground: every probe that finds a walkable surface close under the car.
	local normalSum, hits, carHits = Vector3.zero, 0, 0
	local reach = -up * (rig.halfHeight + RC.GroundProbe)
	for _, offset in rig.probes do
		local hit = workspace:Raycast(cf:PointToWorldSpace(offset), reach, rig.params)
		if hit and hit.Normal.Y >= MIN_GROUND_Y then
			hits += 1
			normalSum += hit.Normal
			if isCarPart(hit.Instance) then
				carHits += 1
			end
		end
	end
	local grounded = hits > 0
	local normal = if grounded then normalSum.Unit else Vector3.yAxis
	rig.grounded = grounded

	-- Speed: a boost beats a CHAOS stop, which beats Auto Drive, which beats the pedals.
	braked = braked or now < (rig.brakeUntil or 0) -- the shop's EMP (CarRig.brake)
	local boosting = now < rig.boostUntil
	local auto = now < rig.autoUntil
	local look = cf.LookVector
	local forward = look - normal * look:Dot(normal)
	forward = if forward.Magnitude > 0.01 then forward.Unit else Vector3.new(0, 0, -1)
	local right = forward:Cross(normal)
	local planar = v - normal * v:Dot(normal)
	local forwardSpeed = planar:Dot(forward)
	-- Tuning (CustomizeService via setTune): the bonus is already capped by CarMods.tune.
	topSpeed += rig.tuneSpeed or 0
	local target, gain
	if boosting then
		target, gain = topSpeed + rig.boostSpeed, RC.Accel
	elseif braked then
		target, gain = 0, RC.Accel
	elseif auto then
		target, gain = rig.autoSpeed, RC.Accel
	else
		target = throttle * (if throttle < 0 then topSpeed * RC.ReverseFactor else topSpeed)
		gain = if throttle == 0 then RC.CoastBrake else RC.Accel * (rig.tuneAccel or 1)
	end
	local accel = forward * ((target - forwardSpeed) * gain) - right * (planar:Dot(right) * RC.LateralGrip * (rig.tuneGrip or 1))
	local sliding = now < (rig.slideUntil or 0)
	if sliding then
		-- 🛢️ On oil (CarRig.wipeout): no engine, no brakes, no grip. The car keeps whatever speed it
		-- has, in whatever direction, and only slowly loses it.
		accel = -planar * rig.slideDrag
	end
	accel = clampMagnitude(accel, RC.MaxAccel)
	if grounded and normal.Y >= HOLD_Y then
		-- Cancel gravity's pull along the slope: the "tyres" hold the car on a ramp.
		accel += (Vector3.yAxis - normal * normal.Y) * workspace.Gravity
	end
	rig.force.Force = if grounded then accel * root.AssemblyMass else Vector3.zero

	-- Steering: a yaw rate around the car's own up axis.
	local yawTarget
	if sliding then
		-- The spin surges and eases, so the slide looks out of control rather than like a turntable.
		yawTarget = rig.spinYaw * (0.45 + 0.55 * math.abs(math.sin((now - rig.slideFrom) * rig.slideWobble)))
	elseif now < rig.spinUntil then
		yawTarget = rig.spinYaw
	elseif auto and not boosting then
		yawTarget = rig.autoYaw * math.clamp(math.abs(forwardSpeed) / RC.FullSteerSpeed, rig.autoMinSteer, 1)
	else
		local reversing = forwardSpeed < -0.5
		local speed = math.abs(forwardSpeed)
		-- Less lock the faster you go, so a quick tap at DRIVE AWAY speed changes lanes instead of
		-- turning the car across the road.
		local from, at = RC.HighSpeedSteerFrom or math.huge, RC.HighSpeedSteerAt or math.huge
		local highSpeed = if at > from then math.clamp((speed - from) / (at - from), 0, 1) else 0
		local lock = 1 - highSpeed * (1 - (RC.HighSpeedSteerScale or 1))
		yawTarget = -steer * RC.SteerRate * lock * math.clamp(speed / RC.FullSteerSpeed, 0, 1) * (if reversing then -1 else 1)
	end
	local yawAccel = math.clamp((yawTarget - spin:Dot(up)) * RC.YawResponse, -RC.MaxYawAccel, RC.MaxYawAccel)

	-- Pitch and roll: follow the ground's slope on the ground, turn upright in the air.
	local targetUp = if grounded then normal else Vector3.yAxis
	local kP = if grounded then RC.GroundTilt else RC.AirTilt
	local kD = if grounded then RC.GroundTiltDamping else RC.AirTiltDamping
	local tiltRate = spin - up * spin:Dot(up)
	local tiltAccel = clampMagnitude(up:Cross(targetUp) * kP - tiltRate * kD, RC.MaxTiltAccel)
	local alpha = cf:VectorToObjectSpace(up * yawAccel + tiltAccel)
	rig.torque.Torque = cf:VectorToWorldSpace(alpha * rig.inertia)

	-- Beached: off the ground and stopped, or resting only on other cars.
	local flatSpeed = Vector3.new(v.X, 0, v.Z).Magnitude
	local stuckFor = nil
	if grounded and carHits == hits then
		stuckFor = RC.OnCarsSeconds
	elseif not grounded and flatSpeed < RC.UnstickSpeed and math.abs(v.Y) < RC.UnstickSpeed then
		stuckFor = RC.UnstickSeconds
	end
	if stuckFor and now >= rig.nextUnstick then
		rig.stuckSince = rig.stuckSince or now
		if now - rig.stuckSince >= stuckFor and stuckHandler then
			rig.stuckSince = nil
			rig.nextUnstick = now + 3
			task.spawn(stuckHandler, rig.model)
		end
	else
		rig.stuckSince = nil
	end
end

-- Raises the car's top speed by extraSpeed * BoostSpeedScale for `duration` seconds and drives it
-- forward at that speed. Overlapping boosts keep the bigger one and the later end.
-- Customization tuning for a host car: { speed = studs/s added to top speed, accel and grip
-- multipliers }. CarMods.tune makes the numbers and caps the speed; nil puts the car back to stock.
function CarRig.setTune(root: BasePart, tune: { speed: number, accel: number, grip: number }?)
	local rig = rigs[root]
	if not rig then
		return
	end
	rig.tuneSpeed = if tune then math.clamp(tune.speed, 0, 50) else 0
	rig.tuneAccel = if tune then math.clamp(tune.accel, 1, 2) else 1
	rig.tuneGrip = if tune then math.clamp(tune.grip, 1, 2) else 1
end

function CarRig.boost(root: BasePart, extraSpeed: number, duration: number): boolean
	local rig = rigs[root]
	if not rig then
		return false
	end
	local now = os.clock()
	if now >= rig.boostUntil then
		rig.boostSpeed = 0
	end
	rig.boostSpeed = math.max(rig.boostSpeed, extraSpeed * RC.BoostSpeedScale)
	rig.boostUntil = math.max(rig.boostUntil, now + duration)
	return true
end

-- Stops the car for `duration` seconds, like the old CHAOS Brake / EMP (a boost still wins).
function CarRig.brake(root: BasePart, duration: number): boolean
	local rig = rigs[root]
	if not rig then
		return false
	end
	rig.brakeUntil = math.max(rig.brakeUntil or 0, os.clock() + duration)
	return true
end

-- Spins the car at yawRate rad/s (positive = left) for `duration` seconds; it keeps driving.
function CarRig.spin(root: BasePart, duration: number, yawRate: number): boolean
	local rig = rigs[root]
	if not rig then
		return false
	end
	rig.spinUntil = math.max(rig.spinUntil, os.clock() + duration)
	rig.spinYaw = yawRate
	return true
end

-- 🛢️ A wipeout: for `duration` seconds the car has no grip and no engine and spins at up to
-- yawRate rad/s (positive = left), after a shove of `kick` studs/s (world space; nil = none).
-- It slides wherever its speed takes it and bounces off what it meets. opts: { drag, wobble }.
function CarRig.wipeout(root: BasePart, duration: number, yawRate: number, kick: Vector3?, opts): boolean
	local rig = rigs[root]
	if not rig then
		return false
	end
	local now = os.clock()
	rig.slideFrom = now
	rig.slideUntil = math.max(rig.slideUntil or 0, now + duration)
	rig.slideDrag = math.clamp(opts and tonumber(opts.drag) or 0.5, 0, 5)
	rig.slideWobble = math.clamp(opts and tonumber(opts.wobble) or 5, 0, 20)
	rig.spinYaw = yawRate
	if kick and kick == kick then
		root:ApplyImpulse(clampMagnitude(kick, 80) * root.AssemblyMass)
	end
	return true
end

-- Auto Drive: drive at `speed` studs/s, turning at `yaw` rad/s (scaled by speed, never below
-- minSteer). Lasts AutopilotHold seconds unless refreshed.
function CarRig.setAutopilot(root: BasePart, speed: number, yaw: number, minSteer: number)
	local rig = rigs[root]
	if not rig then
		return
	end
	rig.autoSpeed, rig.autoYaw, rig.autoMinSteer = speed, yaw, minSteer
	rig.autoUntil = os.clock() + RC.AutopilotHold
end

function CarRig.clearAutopilot(root: BasePart?)
	local rig = if root then rigs[root] else nil
	if rig then
		rig.autoUntil = 0
	end
end

-- Until when a boost or spin is steering this car (0 if neither ever has).
function CarRig.overriddenUntil(root: BasePart): number
	local rig = rigs[root]
	return if rig then math.max(rig.boostUntil, rig.spinUntil, rig.slideUntil or 0) else 0
end

-- Called (in its own thread) with the car model when a car is beached. TrafficService sets this.
function CarRig.setStuckHandler(handler: (Model) -> ())
	stuckHandler = handler
end

return CarRig
