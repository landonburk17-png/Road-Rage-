--[[
	DriverAvatarController: you can see who's driving (Landon 2026-12-03: "put the player model in the
	car with one hand on the wheel and one on the phone"). Brief: docs/PHONE_AND_FIRST_PERSON.md.

	The host keeps every player's Roblox character for proximity voice but hides it (Transparency 1)
	and sits it on the hidden VehicleSeat at the car's centre. This builds, on each device and for
	nobody else, a visible copy of each nearby player's avatar and seats it in their car:
	  - Drivers sit on the driver's side, both hands on the wheel. The wheel is placed from the
	    avatar's own shoulders and arm length (and sized from its shoulder width), then checked against
	    the bone lengths so every grip is within reach at any scale. While that player's phone is open
	    (Player attribute PhoneUp, from PhoneService) the left hand holds a small phone (sized from
	    the head) at chest height under the chin, a little left of centre, the right hand moves to the
	    top of the wheel and the head tips down to the screen (Landon 2026-12-04: the phone is on the
	    left of the screen, so it's operated out of the left hand). Which hand is
	    Config.DriverAvatar.PhoneHand; your own copy follows FirstPerson.phoneSide() (the side of the
	    screen your phone is on) when known. Poses blend over Config.DriverAvatar.BlendSeconds.
	  - Passengers (Player attribute RideIn) sit in the cabin slot of the Seat RideService welded in
	    (its RideSeat attribute; the Seat is found by the character's SeatPart or the Seat's
	    Occupant): the front passenger mirrors the driver, rear riders sit behind under the roof
	    (CarCabin.seatEye; the Seat's own position is only for spreading voices). Hands in the lap,
	    the phone in the same hand as a driver's when theirs is open.
	  - The avatar's eyes go exactly where first person's eyes are (CarCabin, shared with
	    FirstPersonController), and Model:ScaleTo fits it: hips a little above the body's bottom,
	    head under the roof. Hats that would still poke through the roof aren't drawn.
	  - Cars with a visible avatar have their glass drawn see-through on this device
	    (LocalTransparencyModifier = Config.DriverAvatar.GlassSeeThrough; lights never), put back
	    exactly when the avatar goes.
	  - Your own copy shows in the chase camera. In first person its head (and head accessories) aren't
	    drawn once the camera is within HideHeadWithin of its eyes, and while the phone is open its
	    phone arm (the left) isn't either (FirstPersonController's own hand holds the 2D phone); its
	    other hand (the right) stays on the cockpit wheel's rim (FirstPerson.wheel()), and with the
	    phone closed both hands do. That wheel is first person's, a fixed distance from the camera,
	    so when the scaled copy's arms can't reach it the copy slides forward (smoothly, at most
	    FirstPersonMaxShift studs) until every hand on the rim is within reach; the same goes for the
	    driver's copy when you look from their passenger seat.

	How a copy is made: the character is cloned locally (Archivable switched on for the clone and put
	back), then stripped of scripts, sounds (Sound, every Audio API instance and Wire: a cloned Wire
	still points at the speaker's real mic, which would play their voice twice and skip the
	window-up muffle), tools, GUIs, effects and physics constraints (a rig on
	Roblox's newer AnimationConstraint joints gets the matching Motor6Ds first), its parts
	made non-colliding, non-querying, shadowless, massless and visible again (the server set them to
	Transparency 1), the face too. The Humanoid stays (clothing and body colours need it) with its
	state machine, name and health display off. Only the HumanoidRootPart is anchored: it's moved with
	the car every frame and every limb follows through its Motor6D, posed with Motor6D.Transform
	(R15 and R6 joint names; a rig with neither just sits). Arms reach their targets with two-bone IK.
	Copies live in a Folder this device made in workspace, so nothing replicates. A copy made before
	the appearance loaded (AppearanceWait ran out) is made again once it loads, and any copy is made
	again RestyleDelay after clothing, accessories or body colours are added to or removed from the
	real character.

	Cost: at most MaxAvatars copies, nearest the camera first within Range; at most BuildsPerScan
	clones per scan; no instances made per frame (one BulkMoveTo for the props). Copies beyond
	NearDistance re-pose only every FarPoseSeconds (they still follow their car every frame). Nothing
	goes over the network here: the phone's up/down is PhoneController's PhoneAction "up".

	Fits with
	  - FirstPersonController: it hides the real (hidden) character and the car parts in the way;
	    this never touches those. While first person is busy (FirstPerson.isBusy) the glass of the car
	    you look from is left alone, so neither records the other's LocalTransparencyModifier.
	  - The glass step runs before first person (Camera - 2); posing runs after every camera step
	    (Camera + 5), so the hands meet the wheel first person placed this frame.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local CarCabin = require(script.Parent:WaitForChild("CarCabin"))

local DriverAvatar = {}

local DA = Config.DriverAvatar
local FC = Config.FirstPerson
local player = Players.LocalPlayer

local IDENTITY = CFrame.identity
local SEAT_FOLDER = "RoadRageRideSeats" -- RideService's passenger Seats live here in the car
local PHONE_UP = "PhoneUp"

local controllers = nil
local broken = false
local folder: Folder? = nil
local avatars = {} -- [Player] = avatar (see build)
local cabins = {} -- [Model car] = { root, geo, count, nextCheck, version, glass = { BasePart }, hasWheel }
local glassOn = {} -- [Model car] = { version, saved = { [BasePart] = LocalTransparencyModifier before } }
local retryAt = {} -- [Player] = os.clock() before which no copy is attempted again
local firstSeen = setmetatable({}, { __mode = "k" }) -- [character] = os.clock() first seen
local appearanceReady = setmetatable({}, { __mode = "k" }) -- [character] = true (CharacterAppearanceLoaded)
local nextScan = 0
local cabinVersion = 0
local moveParts, moveCFrames = {}, {} -- reused every frame for BulkMoveTo

local function ease(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
end

local function approach(current: number, target: number, rate: number, dt: number): number
	return current + (target - current) * (1 - math.exp(-rate * dt))
end

-- A point on a wheel's rim (the rim lies in the wheel's XY plane; 90 degrees = top).
local function rimPoint(wheel: CFrame, radius: number, degrees: number): Vector3
	local a = math.rad(degrees)
	return wheel:PointToWorldSpace(Vector3.new(math.cos(a) * radius, math.sin(a) * radius, 0))
end

-- Arm sides are 1 (right) and -1 (left) everywhere here, as in the rig tables and solveArm.
-- The hand that holds the phone when nothing better is known (other players' copies always).
local function defaultPhoneSide(): number
	return if DA.PhoneHand == "Right" then 1 else -1
end

-- The rim angle of the hand on `side` with both hands on the wheel.
local function gripOf(side: number): number
	return if side > 0 then DA.RightGrip else DA.LeftGrip
end

-- The rim angle of the hand on `side` while the other hand holds the phone: near the top, on its
-- own side of it. PhoneGrip is given for the right hand; a left hand mirrors it about the top.
local function phoneGripOf(side: number): number
	return if side > 0 then DA.PhoneGrip else 180 - DA.PhoneGrip
end

--------------------------------------------------------------------------------------------------
-- Cars
--------------------------------------------------------------------------------------------------

local function nameHas(name: string, words: { string }): boolean
	local lower = string.lower(name)
	for _, word in words do
		if string.find(lower, word, 1, true) then
			return true
		end
	end
	return false
end

-- The car's measured cabin, re-measured when its parts change (checked every CabinCheckSeconds).
local function cabinOf(car: Model, now: number)
	local root = car.PrimaryPart
	if not root then
		return nil
	end
	local cabin = cabins[car]
	if cabin and cabin.root == root and now < cabin.nextCheck then
		return cabin
	end
	local descendants = car:GetDescendants()
	if cabin and cabin.root == root and #descendants == cabin.count then
		cabin.nextCheck = now + DA.CabinCheckSeconds
		return cabin
	end
	local geo = CarCabin.measure(descendants, root)
	CarCabin.driverEye(geo)
	local glass = {}
	for _, box in geo.boxes do
		local part = box.part
		if box.glass and part.Material ~= Enum.Material.Neon and not nameHas(part.Name, DA.NotGlassNames) then
			table.insert(glass, part)
		end
	end
	local hasWheel = false
	for _, item in descendants do
		if item:IsA("BasePart") and item.Transparency < 1 and string.find(string.lower(item.Name), "steering", 1, true) then
			hasWheel = true
			break
		end
	end
	cabinVersion += 1
	cabin = { root = root, geo = geo, count = #descendants, nextCheck = now + DA.CabinCheckSeconds, version = cabinVersion, glass = glass, hasWheel = hasWheel }
	cabins[car] = cabin
	return cabin
end

-- The Seat RideService sat `who` in: the character's SeatPart, else the Seat whose Occupant it is.
local function seatOf(car: Model, who: Player): Seat?
	local seats = car:FindFirstChild(SEAT_FOLDER)
	local character = who.Character
	if not seats or not character then
		return nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local part = humanoid and humanoid.SeatPart
	if part and part:IsA("Seat") and part.Parent == seats then
		return part
	end
	for _, seat in seats:GetChildren() do
		if seat:IsA("Seat") and seat.Occupant and seat.Occupant.Parent == character then
			return seat
		end
	end
	return nil
end

-- The passenger slot (RideService's RideSeat: 1 front, 2 rear left, 3 rear right); 1 until known.
local function slotOf(seat: Seat?): number
	local slot = seat and seat:GetAttribute("RideSeat")
	if typeof(slot) == "number" and (slot == 2 or slot == 3) then
		return slot
	end
	return 1
end

--------------------------------------------------------------------------------------------------
-- See-through glass (this device only)
--------------------------------------------------------------------------------------------------

local function restoreGlass(car: Model)
	local entry = glassOn[car]
	if entry then
		for part, original in entry.saved do
			part.LocalTransparencyModifier = original
		end
		glassOn[car] = nil
	end
end

local function applyGlass(car: Model, cabin)
	local saved = {}
	for _, part in cabin.glass do
		local original = part.LocalTransparencyModifier
		saved[part] = original
		if original < DA.GlassSeeThrough then
			part.LocalTransparencyModifier = DA.GlassSeeThrough
		end
	end
	glassOn[car] = { version = cabin.version, saved = saved }
end

-- Every frame, before first person's step: glass on exactly the cars with a shown avatar, except
-- the car first person looks from while it's busy (it records and restores those parts itself).
local function updateGlass()
	local fp = controllers and controllers.FirstPersonController
	local skip = nil
	if fp and fp.isBusy and fp.isBusy() then
		skip = (CarCabin.viewCar(player))
	end
	local want = {}
	for _, av in avatars do
		if av.car and av.car ~= skip and av.car.Parent then
			want[av.car] = true
		end
	end
	for car, entry in glassOn do
		local cabin = cabins[car]
		if not want[car] or not cabin or cabin.version ~= entry.version then
			restoreGlass(car)
		end
	end
	for car in want do
		local cabin = cabins[car]
		if cabin and not glassOn[car] then
			applyGlass(car, cabin)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- The rig
--------------------------------------------------------------------------------------------------

local R15 = {
	root = "Root", waist = "Waist", neck = "Neck",
	arms = { [1] = { "RightShoulder", "RightElbow", "RightWrist" }, [-1] = { "LeftShoulder", "LeftElbow", "LeftWrist" } },
	legs = { [1] = { "RightHip", "RightKnee" }, [-1] = { "LeftHip", "LeftKnee" } },
}
local R6 = {
	root = "RootJoint", neck = "Neck",
	arms = { [1] = { "Right Shoulder" }, [-1] = { "Left Shoulder" } },
	legs = { [1] = { "Right Hip" }, [-1] = { "Left Hip" } },
}

local function joint(motor: Motor6D?)
	if not motor or not motor.Part0 or not motor.Part1 then
		return nil
	end
	local rc = motor.C0.Rotation
	return { motor = motor, c0 = motor.C0, c1inv = motor.C1:Inverse(), rc = rc, rcInv = rc:Inverse(), part1 = motor.Part1 }
end

-- A rotation `r` in the joint's parent part's axes (X right, Y up, -Z forward), as a Transform.
local function bodyRot(j, r: CFrame): CFrame
	return j.rcInv * r * j.rc
end

-- Reads (or re-reads, after ScaleTo) the joints the poses use. Sets av.rig to "R15", "R6" or "none".
local function readJoints(av)
	local motors = {}
	for _, item in av.model:GetDescendants() do
		if item:IsA("Motor6D") and not motors[item.Name] then
			motors[item.Name] = item
		end
	end
	local function chain(names: { string })
		local list = {}
		for index, name in names do
			local j = joint(motors[name])
			if not j then
				return nil
			end
			list[index] = j
		end
		return list
	end
	for _, spec in { { "R15", R15 }, { "R6", R6 } } do
		local names = spec[2]
		local root, neck = joint(motors[names.root]), joint(motors[names.neck])
		local waist = if names.waist then joint(motors[names.waist]) else nil
		if root and neck and (waist or not names.waist) then
			local J = { root = root, neck = neck, waist = waist, arms = {}, legs = {} }
			for _, side in { 1, -1 } do
				J.arms[side] = chain(names.arms[side])
				J.legs[side] = chain(names.legs[side])
			end
			av.rig, av.joints = spec[1], J
			return
		end
	end
	av.rig, av.joints = "none", nil
end

-- Root-space (HumanoidRootPart frame) CFrames of the arms' parent (the torso), the head and the
-- hips' parent for a torso pose, writing the Transforms when `write`.
local function fkTorso(av, recline: number, headPitch: number, headYaw: number, write: boolean)
	local J = av.joints
	local tRoot = bodyRot(J.root, CFrame.Angles(recline, 0, 0))
	local tNeck = bodyRot(J.neck, CFrame.Angles(-headPitch, headYaw, 0))
	local torso, hipParent
	if J.waist then
		hipParent = J.root.c0 * tRoot * J.root.c1inv
		torso = hipParent * J.waist.c0 * J.waist.c1inv
	else
		torso = J.root.c0 * tRoot * J.root.c1inv
		hipParent = torso
	end
	local head = torso * J.neck.c0 * tNeck * J.neck.c1inv
	if write then
		J.root.motor.Transform = tRoot
		if J.waist then
			J.waist.motor.Transform = IDENTITY
		end
		J.neck.motor.Transform = tNeck
	end
	return torso, head, hipParent
end

-- The seated measurements at the copy's current scale (root space): eyes, top of the head, the
-- point between the hips, seated height (eyes above hips) and the arm bones for IK.
local function measureRig(av)
	readJoints(av)
	local head = av.head
	local headCF, hip
	if av.rig == "none" then
		headCF = av.hrp.CFrame:ToObjectSpace(head.CFrame)
		hip = Vector3.new(0, -av.hrp.Size.Y / 2, 0)
	else
		local J = av.joints
		local _, headFrame, hipParent = fkTorso(av, math.rad(DA.Recline), 0, 0, false)
		headCF = headFrame
		local sum, count = Vector3.zero, 0
		for _, side in { 1, -1 } do
			local leg = J.legs[side]
			if leg then
				sum += (hipParent * leg[1].c0).Position
				count += 1
			end
		end
		hip = if count > 0 then sum / count else hipParent.Position - Vector3.new(0, av.hrp.Size.Y / 2, 0)
		-- Arm bones in each shoulder's joint frame (Transform identity): R15 shoulder -> elbow and
		-- elbow -> hand centre; R6 shoulder -> the hand end of the arm.
		av.bones = {}
		for _, side in { 1, -1 } do
			local arm = J.arms[side]
			if arm and #arm == 3 then
				av.bones[side] = { (arm[1].c1inv * arm[2].c0).Position, (arm[2].c1inv * arm[3].c0 * arm[3].c1inv).Position }
			elseif arm then
				local part = arm[1].part1
				av.bones[side] = { (arm[1].c1inv * CFrame.new(0, -part.Size.Y * 0.4, 0)).Position }
			end
		end
	end
	local size = head.Size
	av.eye = headCF:PointToWorldSpace(Vector3.new(0, size.Y * DA.EyeAboveHeadCentre, -size.Z * DA.EyeAheadOfHeadCentre))
	av.headTop = headCF.Position.Y + size.Y / 2
	av.hip = hip
	av.seated = math.max(av.eye.Y - hip.Y, 0.05)
	-- The phone's size unit: the head's height (a Roblox hand is about as wide as the head, so hand
	-- widths made a tablet), never more than half the seated height for an outsized head mesh.
	av.phoneUnit = math.min(size.Y, av.seated * 0.5)
	-- The hand's width: sets how far behind the phone the hand's centre sits.
	local hand = nil
	local arm = if av.rig ~= "none" then (av.joints.arms[defaultPhoneSide()] or av.joints.arms[-defaultPhoneSide()]) else nil
	if av.rig == "R15" and arm then
		hand = arm[3].part1
	elseif av.rig == "R6" and arm then
		hand = arm[1].part1
	end
	av.handWidth = if hand then math.min(hand.Size.X, hand.Size.Z) * (if av.rig == "R6" then 0.6 else 1) else size.X * 0.25
end

-- Two-bone IK (one bone on R6): the hand of arm `side` to `target` (root space), elbow toward the pole.
local function solveArm(av, side: number, torso: CFrame, target: Vector3)
	local arm = av.joints.arms[side]
	local bones = av.bones[side]
	if not arm or not bones then
		return
	end
	local shoulder = arm[1]
	local frame = torso * shoulder.c0
	local pivot = frame.Position
	local toTarget = target - pivot
	if #arm == 1 then
		shoulder.motor.Transform = CFrame.fromRotationBetweenVectors(bones[1], frame:VectorToObjectSpace(toTarget))
		return
	end
	local v1, v2 = bones[1], bones[2]
	local a, b = v1.Magnitude, v2.Magnitude
	local distance = toTarget.Magnitude
	local dir = if distance > 1e-4 then toTarget / distance else Vector3.new(0, 0, -1)
	distance = math.clamp(distance, math.abs(a - b) + 1e-3, a + b - 1e-3)
	local pole = Vector3.new(side * DA.ElbowOut, -1, DA.ElbowBack)
	local perp = pole - dir * pole:Dot(dir)
	if perp.Magnitude < 1e-4 then
		perp = Vector3.new(side, 0, 0) - dir * dir.X * side
	end
	perp = perp.Unit
	local cosA = math.clamp((a * a + distance * distance - b * b) / (2 * a * distance), -1, 1)
	local sinA = math.sqrt(1 - cosA * cosA)
	local elbow = pivot + (dir * cosA + perp * sinA) * a
	local hand = pivot + dir * distance
	local r1 = CFrame.fromRotationBetweenVectors(v1, frame:VectorToObjectSpace(elbow - pivot))
	local elbowFrame = frame * r1 * shoulder.c1inv * arm[2].c0
	local r2 = CFrame.fromRotationBetweenVectors(v2, elbowFrame:VectorToObjectSpace(hand - elbow))
	shoulder.motor.Transform = r1
	arm[2].motor.Transform = r2
	arm[3].motor.Transform = IDENTITY
end

local function setLegs(av)
	if av.rig == "none" then
		return
	end
	local pitch = math.rad(DA.HipPitch - DA.Recline)
	local spread = math.rad(DA.LegSpread)
	for _, side in { 1, -1 } do
		local leg = av.joints.legs[side]
		if leg then
			leg[1].motor.Transform = bodyRot(leg[1], CFrame.Angles(0, -side * spread, 0) * CFrame.Angles(pitch, 0, 0))
			if leg[2] then
				leg[2].motor.Transform = bodyRot(leg[2], CFrame.Angles(-math.rad(DA.KneeBend), 0, 0))
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Building a copy
--------------------------------------------------------------------------------------------------

-- Whether `character`'s clothing and accessories have arrived.
local function appearanceLoaded(who: Player, character: Model): boolean
	if appearanceReady[character] then
		return true
	end
	if who.Character ~= character then
		return false
	end
	local ok, loaded = pcall(who.HasAppearanceLoaded, who)
	return ok and loaded == true
end

local function characterReady(who: Player, now: number): boolean
	local character = who.Character
	if not character or not character:FindFirstChildOfClass("Humanoid") then
		return false
	end
	local hrp, head = character:FindFirstChild("HumanoidRootPart"), character:FindFirstChild("Head")
	if not hrp or not hrp:IsA("BasePart") or not head or not head:IsA("BasePart") then
		return false
	end
	if appearanceLoaded(who, character) then
		return true
	end
	local seen = firstSeen[character]
	if not seen then
		firstSeen[character] = now
		return false
	end
	return now - seen >= DA.AppearanceWait
end

local function stripped(item: Instance): boolean
	if item:IsA("Constraint") then
		return not item:IsA("RigidConstraint") -- new accessories hang on a RigidConstraint
	end
	-- The copy is only something to look at and carries no sound. Every Audio API instance (the
	-- default voice setup puts an AudioEmitter on the character) and every Wire goes: a cloned Wire
	-- still points at the speaker's real AudioDeviceInput, so it would play their voice a second time
	-- from the copy, and past JamService's window-up muffle and tune out, which re-route only the
	-- real wires.
	local class = item.ClassName
	if class == "Wire" or string.sub(class, 1, 5) == "Audio" or class == "VoiceChannel" then
		return true
	end
	return item:IsA("LuaSourceContainer") or item:IsA("Sound") or item:IsA("SoundEffect") or item:IsA("ForceField") or item:IsA("Animator")
		or item:IsA("Tool") or item:IsA("LayerCollector") or item:IsA("ParticleEmitter") or item:IsA("Trail")
		or item:IsA("Beam") or item:IsA("Light") or item:IsA("Fire") or item:IsA("Smoke") or item:IsA("Sparkles")
		or item:IsA("BodyMover") or item:IsA("ProximityPrompt") or item:IsA("ClickDetector") or item:IsA("Highlight")
		or item:IsA("Explosion")
end

local function newProp(parent: Instance, name: string, color: Color3, material: Enum.Material): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Massless = true
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Material = material
	part.Color = color
	part.Transparency = 1
	part.Size = Vector3.new(0.1, 0.1, 0.1)
	part.Parent = parent
	return part
end

-- The body part an accessory hangs on (its weld, or its RigidConstraint's other attachment).
local function attachedTo(handle: BasePart): BasePart?
	for _, item in handle:GetDescendants() do
		local other = nil
		if item:IsA("JointInstance") or item:IsA("WeldConstraint") then
			local p0, p1 = (item :: any).Part0, (item :: any).Part1
			other = if p0 == handle then p1 else p0
		elseif item:IsA("RigidConstraint") then
			local a0, a1 = item.Attachment0, item.Attachment1
			local other0 = a0 and a0.Parent
			local other1 = a1 and a1.Parent
			other = if other0 == handle then other1 else other0
		end
		if other and other:IsA("BasePart") and other ~= handle then
			return other
		end
	end
	return nil
end

local HEAD_TYPES = { Hat = true, Hair = true, Face = true, Eyebrow = true, Eyelash = true }

-- Turns a fresh clone into a copy ready to seat; nil if it isn't a usable character.
local function prepare(who: Player, character: Model, copy: Model)
	-- Rigs on Roblox's newer joints hold their limbs with AnimationConstraints instead of Motor6Ds.
	-- Those are constraints (stripped below), and a limb left without a joint would drop out of
	-- the anchored assembly, so each becomes the Motor6D it stands for (same name, same attachment
	-- frames) before stripping, and the poses below work on it like any other rig.
	local jointed = {}
	for _, item in copy:GetDescendants() do
		if item:IsA("Motor6D") and item.Part1 then
			jointed[item.Part1] = true
		end
	end
	for _, item in copy:GetDescendants() do
		if item:IsA("AnimationConstraint") then
			local a0, a1 = item.Attachment0, item.Attachment1
			local p0, p1 = a0 and a0.Parent, a1 and a1.Parent
			if a0 and a1 and p0 and p1 and p0:IsA("BasePart") and p1:IsA("BasePart") and not jointed[p1] then
				local motor = Instance.new("Motor6D")
				motor.Name = item.Name
				motor.Part0, motor.Part1 = p0, p1
				motor.C0, motor.C1 = a0.CFrame, a1.CFrame
				motor.Parent = p1
				jointed[p1] = true
			end
		end
	end
	for _, item in copy:GetDescendants() do
		if item.Parent and stripped(item) then
			item:Destroy()
		end
	end
	local hrp = copy:FindFirstChild("HumanoidRootPart")
	local head = copy:FindFirstChild("Head")
	local humanoid = copy:FindFirstChildOfClass("Humanoid")
	if not hrp or not hrp:IsA("BasePart") or not head or not head:IsA("BasePart") or not humanoid then
		return nil
	end
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	humanoid.NameDisplayDistance = 0
	humanoid.HealthDisplayDistance = 0
	humanoid.BreakJointsOnDeath = false
	humanoid.RequiresNeck = false
	humanoid.AutoRotate = false
	humanoid.PlatformStand = true
	humanoid.AutomaticScalingEnabled = false -- ScaleTo below owns the size
	pcall(function()
		humanoid.EvaluateStateMachine = false
	end)
	for _, item in copy:GetDescendants() do
		if item:IsA("BasePart") then
			item.Anchored = item == hrp
			item.CanCollide = false
			item.CanQuery = false
			item.CanTouch = false
			item.CastShadow = false
			item.Massless = true
			item.Transparency = if item == hrp then 1 else 0 -- the server hid them all
			item.LocalTransparencyModifier = 0
		elseif item:IsA("Decal") then -- the face (Texture is a Decal too)
			item.Transparency = 0
		elseif item:IsA("Motor6D") then
			item.Enabled = true -- (a rig on the newer joints may carry its Motor6Ds switched off)
			item.Transform = IDENTITY
		end
	end
	copy.Name = "Avatar_" .. who.UserId
	copy.PrimaryPart = hrp

	local av = {
		player = who, source = character, model = copy, hrp = hrp, head = head,
		baseScale = copy:GetScale(), fit = 1,
		car = nil, carRoot = nil, passenger = false, slot = 1, cabinVersion = -1,
		seatCF = IDENTITY, roof = math.huge, fpShift = Vector3.zero,
		wheelBase = IDENTITY, wheelRadius = FC.Cockpit.WheelRadius, shoulders = nil, reach = nil,
		early = false, staleAt = nil, watches = {},
		phoneW = 0, phoneSide = defaultPhoneSide(), steer = 0, nextPose = 0, poseDirty = true,
		hideHead = false, hideArm = 0, hideDirty = true, roofHidden = {}, hatCheckAt = math.huge,
		phoneLocal = {}, screenLocal = {}, phoneHand = {}, wheelLocal = IDENTITY, -- phone ones by [side] of its hand
		phoneShown = false, wheelShown = false,
	}
	measureRig(av)

	-- What first person hides on your own copy: the head, its decals and accessories on it; the
	-- arm holding the phone and anything worn on it (both arms' sets are kept, [side], since your
	-- phone hand follows the side of the screen the phone is on).
	local headSet, armSets = { [head] = true }, { [1] = {}, [-1] = {} }
	for _, item in head:GetDescendants() do
		if item:IsA("Decal") then
			headSet[item] = true
		end
	end
	local armParts = {} -- [BasePart] = side
	if av.rig ~= "none" then
		for _, side in { 1, -1 } do
			for _, j in av.joints.arms[side] or {} do
				armParts[j.part1] = side
				armSets[side][j.part1] = true
			end
		end
	end
	av.headAccessories = {}
	for _, accessory in copy:GetChildren() do
		if accessory:IsA("Accessory") then
			local handle = accessory:FindFirstChild("Handle")
			if handle and handle:IsA("BasePart") then
				local on = attachedTo(handle)
				local onHead = on == head or (on == nil and HEAD_TYPES[accessory.AccessoryType.Name] == true)
				local set = if onHead then headSet elseif on and armParts[on] then armSets[armParts[on]] else nil
				if set then
					set[handle] = true
					for _, item in handle:GetDescendants() do
						if item:IsA("Decal") then
							set[item] = true
						end
					end
				end
				if onHead then
					table.insert(av.headAccessories, handle)
				end
			end
		end
	end
	av.headSet, av.armSets = headSet, armSets

	-- Props: the phone (body + glowing screen) and a small wheel for drivers.
	local props = Instance.new("Folder")
	props.Name = "Props_" .. who.UserId
	av.props = props
	av.phone = newProp(props, "Phone", DA.PhoneColor, Enum.Material.SmoothPlastic)
	av.screen = newProp(props, "Screen", DA.ScreenColor, Enum.Material.Neon)
	av.wheel = newProp(props, "Wheel", DA.WheelColor, Enum.Material.SmoothPlastic)
	av.wheel.Shape = Enum.PartType.Cylinder -- sized in layout, from the avatar's arms
	return av
end

-- A local copy of `who`'s character, ready to seat; nil if it can't be made right now. The
-- character's Archivable is switched on only for the Clone (player characters can't be cloned
-- otherwise) and put back at once.
local function build(who: Player)
	local character = who.Character
	if not character or not folder then
		return nil
	end
	local was = character.Archivable
	character.Archivable = true
	local cloned, copy = pcall(character.Clone, character)
	character.Archivable = was
	if not cloned or not copy then
		return nil
	end
	local ok, av = pcall(prepare, who, character, copy)
	if ok and av then
		-- Made before the appearance arrived (AppearanceWait ran out): made again once it loads.
		av.early = not appearanceLoaded(who, character)
		-- Clothing, accessories or body colours changing on the real character: made again shortly
		-- after (the delay lets a whole outfit arrive before one new clone).
		local function restyle(child: Instance)
			if child:IsA("Clothing") or child:IsA("ShirtGraphic") or child:IsA("Accessory") or child:IsA("BodyColors") then
				av.staleAt = os.clock() + DA.RestyleDelay
				nextScan = math.min(nextScan, av.staleAt)
			end
		end
		table.insert(av.watches, character.ChildAdded:Connect(restyle))
		table.insert(av.watches, character.ChildRemoved:Connect(restyle))
		return av
	end
	copy:Destroy() -- (prepare makes the props last, so a failed copy has none)
	if not ok then
		error(av, 0)
	end
	return nil
end

local function removeAvatar(who: Player)
	local av = avatars[who]
	if av then
		avatars[who] = nil
		for _, connection in av.watches do
			connection:Disconnect()
		end
		av.model:Destroy()
		av.props:Destroy()
	end
end

-- Hides or shows the copy without destroying it (its car went for a moment).
local function park(av)
	av.car, av.carRoot = nil, nil
	av.model.Parent = nil
	av.props.Parent = nil
end

--------------------------------------------------------------------------------------------------
-- Seating
--------------------------------------------------------------------------------------------------

-- The grips each hand must reach: { arm side, rim angle }. Both hands' phone grips are in, so the
-- wheel fits whichever hand holds the phone.
local function grips()
	return { { -1, gripOf(-1) }, { 1, gripOf(1) }, { 1, phoneGripOf(1) }, { -1, phoneGripOf(-1) } }
end

-- The wheel the copy holds (root space, before steering), placed from its own arms so the hands
-- reach the rim at any scale: ahead of and below the shoulders by fractions of the arm's length,
-- sized from the shoulder width, then moved in or out until every grip is within the bones' reach.
-- Also records each shoulder and its reach, for first person's fixed wheel (see step).
local function placeWheel(av)
	local K = FC.Cockpit
	local tilt = CFrame.Angles(-math.rad(K.WheelTilt), 0, 0)
	local J, bones = av.joints, av.bones
	if av.rig == "none" or not J.arms[1] or not J.arms[-1] or not bones or not bones[1] or not bones[-1] then
		-- No arms to pose: the wheel only has to look right, first person's offsets at the copy's scale.
		av.shoulders, av.reach = nil, nil
		av.wheelRadius = K.WheelRadius * av.fit
		av.wheelBase = CFrame.new(av.eye + Vector3.new(0, -K.WheelDrop * av.fit, -K.WheelDistance * av.fit)) * tilt
		return
	end
	local torso = fkTorso(av, math.rad(DA.Recline), 0, 0, false)
	local shoulders, maxReach, minReach = {}, {}, {}
	local length = math.huge
	for _, side in { 1, -1 } do
		shoulders[side] = (torso * J.arms[side][1].c0).Position
		local b = bones[side]
		local full = if #b == 2 then b[1].Magnitude + b[2].Magnitude else b[1].Magnitude
		length = math.min(length, full)
		if #b == 2 then
			maxReach[side] = full * DA.GripReach
			minReach[side] = math.max(math.abs(b[1].Magnitude - b[2].Magnitude), full * DA.GripMinReach)
		else
			-- A one-bone (R6) arm can't bend: its hand is exactly this far from the shoulder.
			maxReach[side] = full
			minReach[side] = full * DA.GripMinReachStraight
		end
	end
	local mid = (shoulders[1] + shoulders[-1]) / 2
	local half = math.abs(shoulders[1].X - shoulders[-1].X) / 2
	local radius = math.max(math.min(half * DA.WheelRadiusOfShoulders, length * 0.4), 0.05)
	local centre = mid + Vector3.new(0, -DA.WheelDropOfReach * length, -DA.WheelAheadOfReach * length)
	for _ = 1, 8 do
		local cf = CFrame.new(centre) * tilt
		local move = nil
		for _, grip in grips() do
			local side = grip[1]
			local d = rimPoint(cf, radius, grip[2]) - shoulders[side]
			local distance = d.Magnitude
			if distance > maxReach[side] then
				move = -d.Unit * (distance - maxReach[side])
				break
			elseif distance < minReach[side] and distance > 1e-4 then
				move = d.Unit * (minReach[side] - distance)
				break
			end
		end
		if not move then
			break
		end
		centre += move
	end
	av.shoulders, av.reach = shoulders, maxReach
	av.wheelRadius = radius
	av.wheelBase = CFrame.new(centre) * tilt
end

-- Fits the copy to its seat: scale, where the root goes in the car, props, lap and phone targets.
local function layout(av, cabin)
	local geo = cabin.geo
	local eyeCar, roof
	if av.passenger then
		eyeCar, roof = CarCabin.seatEye(geo, av.slot)
	else
		eyeCar, roof = geo.driverEye, geo.driverRoof
	end
	local factor = (eyeCar.Y - (geo.lo.Y + DA.HipAboveBottom)) / av.seated
	if roof < math.huge then
		local room = roof - DA.RoofClearance - eyeCar.Y
		local top = av.headTop - av.eye.Y
		if top > 0 and top * factor > room then
			factor = math.max(room, 0) / top
		end
	end
	local fit = math.clamp(av.fit * factor, DA.MinScale, DA.MaxScale)
	if math.abs(fit / av.fit - 1) > DA.RescaleTolerance then
		local ok = pcall(av.model.ScaleTo, av.model, av.baseScale * fit)
		if ok then
			av.fit = fit
			measureRig(av)
		end
	end
	av.seatCF = CFrame.new(eyeCar - av.eye) -- root space -> car space: the eyes land on first person's
	av.roof = roof
	av.cabinVersion = cabin.version
	setLegs(av)
	placeWheel(av)
	local radius = av.wheelRadius
	av.wheel.Size = Vector3.new(math.max(radius * DA.WheelThickness, 0.02), radius * 2, radius * 2)

	-- The phone, at chest height under the chin a little toward the hand holding it, its screen
	-- facing the eyes. Worked out for either hand ([side]): your own copy's phone hand can change.
	local h, eye = av.seated, av.eye
	local w = av.handWidth
	local size = DA.PhoneSize * av.phoneUnit
	av.phone.Size = size
	av.screen.Size = Vector3.new(size.X * 0.84, size.Y * 0.86, math.max(size.Z * 0.2, 0.01))
	for _, side in { 1, -1 } do
		local at = eye + Vector3.new(side * DA.PhoneSide * h, -DA.PhoneBelow * h, -DA.PhoneAhead * h)
		local phone = CFrame.lookAt(at, eye)
		av.phoneLocal[side] = phone
		av.screenLocal[side] = phone * CFrame.new(0, 0, -(size.Z / 2 + av.screen.Size.Z / 2 - 0.005))
		-- The hand behind the phone (fingers on its back), a quarter hand width past it so the arm
		-- isn't stretched to its full length.
		av.phoneHand[side] = at - phone.LookVector * (size.Z / 2 + w * 0.25) - phone.UpVector * (size.Y * 0.2)
	end
	local hip = av.hip
	av.lap = {
		[1] = hip + Vector3.new(DA.LapSide * h, DA.LapUp * h, -DA.LapAhead * h),
		[-1] = hip + Vector3.new(-DA.LapSide * h, DA.LapUp * h, -DA.LapAhead * h),
	}
	av.roofHidden = {}
	av.hideDirty = true
	av.hatCheckAt = os.clock() + 0.3 -- once the joints have placed the hats
	av.poseDirty = true
end

-- Accessories still poking through the roof once seated aren't drawn.
local function checkHats(av)
	av.hatCheckAt = math.huge
	if not DA.HideHatsThroughRoof or av.roof == math.huge or not av.carRoot then
		return
	end
	local rootCF = av.carRoot.CFrame
	for _, handle in av.headAccessories do
		if handle.Parent then
			local rel = rootCF:ToObjectSpace(handle.CFrame)
			local h = handle.Size * 0.5
			local top = rel.Y + math.abs(rel.RightVector.Y) * h.X + math.abs(rel.UpVector.Y) * h.Y + math.abs(rel.LookVector.Y) * h.Z
			if top > av.roof + DA.RoofClearance then
				av.roofHidden[handle] = true
				for _, item in handle:GetDescendants() do
					if item:IsA("Decal") then
						av.roofHidden[item] = true
					end
				end
			end
		end
	end
	av.hideDirty = true
end

-- `arm`: the side of the arm not drawn (1 right, -1 left), 0 for both drawn.
local function applyHidden(av, head: boolean, arm: number)
	if not av.hideDirty and av.hideHead == head and av.hideArm == arm then
		return
	end
	av.hideHead, av.hideArm, av.hideDirty = head, arm, false
	for item in av.headSet do
		item.LocalTransparencyModifier = if head or av.roofHidden[item] then 1 else 0
	end
	for side, set in av.armSets do
		for item in set do
			item.LocalTransparencyModifier = if arm == side then 1 else 0
		end
	end
	for item in av.roofHidden do
		if not av.headSet[item] and not av.armSets[1][item] and not av.armSets[-1][item] then
			item.LocalTransparencyModifier = 1
		end
	end
end

-- The pose: torso, head, arms (legs are set in layout). `fpWheel`: first person's wheel (world),
-- for the driver of the car first person looks from.
local function pose(av, rootCF: CFrame, fpWheel: CFrame?, fpRadius: number)
	local w = ease(av.phoneW)
	local radius = if fpWheel then fpRadius else av.wheelRadius
	local wheel = if fpWheel then rootCF:ToObjectSpace(fpWheel) else av.wheelBase * CFrame.Angles(0, 0, av.steer)
	av.wheelLocal = wheel * CFrame.Angles(0, math.pi / 2, 0) -- a Cylinder's axis is X: turn it to face the driver
	if av.rig == "none" then
		return
	end
	local headYaw = av.steer * DA.HeadYawPerSteer * (1 - w)
	local torso = fkTorso(av, math.rad(DA.Recline), math.rad(DA.HeadDown) * w, headYaw, true)
	local function rim(degrees: number): Vector3
		return rimPoint(wheel, radius, degrees)
	end
	-- `ps` holds the phone (the left by default), `ws` stays on the wheel (or in the lap).
	local ps = av.phoneSide
	local ws = -ps
	local phoneTarget, otherTarget
	if av.passenger then
		phoneTarget = av.lap[ps]:Lerp(av.phoneHand[ps], w)
		otherTarget = av.lap[ws]
	else
		phoneTarget = rim(gripOf(ps)):Lerp(av.phoneHand[ps], w)
		otherTarget = rim(gripOf(ws)):Lerp(rim(phoneGripOf(ws)), w)
	end
	solveArm(av, ps, torso, phoneTarget)
	solveArm(av, ws, torso, otherTarget)
end

--------------------------------------------------------------------------------------------------
-- Scan: who gets a copy, in which seat
--------------------------------------------------------------------------------------------------

local function scan(now: number, camera: Camera)
	local carsById = {}
	local rageCars = workspace:FindFirstChild("RageCars")
	if rageCars then
		for _, model in rageCars:GetChildren() do
			local id = model:GetAttribute("DriverId")
			if model:IsA("Model") and model.PrimaryPart and typeof(id) == "number" then
				carsById[id] = model
			end
		end
	end
	local camPos = camera.CFrame.Position
	local candidates = {}
	for _, who in Players:GetPlayers() do
		local car, passenger = carsById[who.UserId], false
		if not car then
			local ride = who:GetAttribute("RideIn")
			if typeof(ride) == "number" and carsById[ride] then
				car, passenger = carsById[ride], true
			end
		end
		if car then
			local distance = (car.PrimaryPart.Position - camPos).Magnitude
			if distance <= DA.Range + (if avatars[who] then DA.RangeSlack else 0) then
				table.insert(candidates, { who = who, car = car, passenger = passenger, distance = distance })
			end
		end
	end
	table.sort(candidates, function(a, b)
		return a.distance < b.distance
	end)
	local wanted = {}
	for index = 1, math.min(#candidates, DA.MaxAvatars) do
		wanted[candidates[index].who] = candidates[index]
	end
	for who in avatars do
		if not wanted[who] then
			removeAvatar(who)
		end
	end
	for car in cabins do
		if not car.Parent then
			cabins[car] = nil
		end
	end

	local builds = 0
	for index = 1, math.min(#candidates, DA.MaxAvatars) do
		local entry = candidates[index]
		local who = entry.who
		local av = avatars[who]
		-- Copy it again: a new character (respawn, a new car) once its appearance is in, a copy made
		-- before the appearance loaded once it has, or an outfit that changed (RestyleDelay ago).
		local stale = av ~= nil and who.Character ~= nil and (who.Character ~= av.source
			or (av.early and appearanceLoaded(who, av.source))
			or (av.staleAt ~= nil and now >= av.staleAt))
		if stale and builds < DA.BuildsPerScan and now >= (retryAt[who] or 0) and characterReady(who, now) then
			removeAvatar(who)
			av = nil
		end
		if not av and builds < DA.BuildsPerScan and now >= (retryAt[who] or 0) and characterReady(who, now) then
			builds += 1
			local ok, made = pcall(build, who)
			if ok and made then
				av = made
				avatars[who] = av
			else
				retryAt[who] = now + DA.RetrySeconds
				if not ok then
					warn("[RoadRage] Couldn't copy " .. who.Name .. "'s avatar: " .. tostring(made))
				end
			end
		end
		if av then
			local car = entry.car
			local slot = if entry.passenger then slotOf(seatOf(car, who)) else 1
			if av.car ~= car or av.carRoot ~= car.PrimaryPart or av.passenger ~= entry.passenger or av.slot ~= slot then
				av.car, av.carRoot, av.passenger, av.slot = car, car.PrimaryPart, entry.passenger, slot
				av.cabinVersion = -1 -- lay out again
				av.model.Parent = folder
				av.props.Parent = folder
			end
			local cabin = cabinOf(car, now)
			if cabin and cabin.version ~= av.cabinVersion then
				layout(av, cabin)
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Every frame
--------------------------------------------------------------------------------------------------

local function step(dt: number)
	local camera = workspace.CurrentCamera
	if not camera or not folder then
		return
	end
	local now = os.clock()
	if now >= nextScan then
		nextScan = now + DA.ScanSeconds
		scan(now, camera)
	end
	local fp = controllers and controllers.FirstPersonController
	local fpWheel, fpRadius = nil, FC.Cockpit.WheelRadius
	if fp and fp.wheel then
		local wheelCF, radius = fp.wheel()
		fpWheel = wheelCF
		if typeof(radius) == "number" then
			fpRadius = radius
		end
	end
	local viewCar = if fpWheel then (CarCabin.viewCar(player)) else nil
	local phoneCtl = controllers and controllers.PhoneController
	local ownPhone = phoneCtl ~= nil and phoneCtl.isOpen ~= nil and phoneCtl.isOpen() == true
	-- Your own phone hand: the one first person shows (the side of the screen the phone is on).
	local ownSide = fp and fp.phoneSide and fp.phoneSide() or nil
	if ownSide ~= 1 and ownSide ~= -1 then
		ownSide = defaultPhoneSide()
	end
	local camPos = camera.CFrame.Position
	local blend = dt / math.max(DA.BlendSeconds, 0.01)
	table.clear(moveParts)
	table.clear(moveCFrames)

	for who, av in avatars do
		local car, carRoot = av.car, av.carRoot
		if car and (not car.Parent or car.PrimaryPart ~= carRoot or not carRoot or not carRoot.Parent) then
			park(av) -- streamed out, destroyed or swapped: the next scan seats it again or removes it
			car = nil
		end
		if car and av.cabinVersion >= 0 then
			local own = who == player
			local up = if own then ownPhone else who:GetAttribute(PHONE_UP) == true
			local side = if own then ownSide else defaultPhoneSide()
			if side ~= av.phoneSide then
				av.phoneSide = side
				av.poseDirty = true
			end
			av.phoneW = math.clamp(av.phoneW + (if up then blend else -blend), 0, 1)
			local yawRate = carRoot.AssemblyAngularVelocity:Dot(carRoot.CFrame.UpVector)
			local maxSteer = math.rad(DA.MaxSteer)
			av.steer = approach(av.steer, math.clamp(yawRate * DA.SteerPerYawRate, -maxSteer, maxSteer), DA.SteerSmoothing, dt)

			-- First person's wheel sits a fixed distance from the camera, not from this copy's arms:
			-- slide the copy forward until the hands that show can reach its rim (the wheel hand, the
			-- right by default, always; the phone hand unless your own open phone hides that arm),
			-- smoothly and at most FirstPersonMaxShift.
			local usesFp = fpWheel ~= nil and car == viewCar and not av.passenger
			local carCF = carRoot.CFrame
			local shiftTarget = Vector3.zero
			if usesFp and fpWheel and av.shoulders and av.reach then
				local base = carCF * av.seatCF
				local wEased = ease(av.phoneW)
				local ps = av.phoneSide
				local ws = -ps
				local targets = {
					{ ws, rimPoint(fpWheel, fpRadius, gripOf(ws)):Lerp(rimPoint(fpWheel, fpRadius, phoneGripOf(ws)), wEased) },
				}
				if not (own and ownPhone) then
					table.insert(targets, { ps, rimPoint(fpWheel, fpRadius, gripOf(ps)) })
				end
				local shift = Vector3.zero -- world
				for _, target in targets do
					local side = target[1]
					local need = target[2] - (base:PointToWorldSpace(av.shoulders[side]) + shift)
					local excess = need.Magnitude - av.reach[side]
					if excess > 0 then
						shift += need.Unit * excess
					end
				end
				shiftTarget = carCF:VectorToObjectSpace(shift)
				if shiftTarget.Magnitude > DA.FirstPersonMaxShift then
					shiftTarget = shiftTarget.Unit * DA.FirstPersonMaxShift
				end
			end
			av.fpShift = av.fpShift:Lerp(shiftTarget, 1 - math.exp(-DA.FirstPersonShiftRate * dt))
			local rootCF = carCF * CFrame.new(av.fpShift) * av.seatCF
			av.hrp.CFrame = rootCF -- every limb follows through its Motor6D

			local eyeWorld = rootCF:PointToWorldSpace(av.eye)
			local distance = (eyeWorld - camPos).Magnitude
			if av.poseDirty or usesFp or distance <= DA.NearDistance or now >= av.nextPose then
				av.poseDirty = false
				av.nextPose = now + DA.FarPoseSeconds
				pose(av, rootCF, if usesFp then fpWheel else nil, fpRadius)
			end
			if now >= av.hatCheckAt then
				checkHats(av)
			end

			-- Your own copy around the first-person camera (its head always, while it reaches for
			-- first person's wheel: it may have slid forward of the camera).
			local hideHead = own and (usesFp or distance < DA.HideHeadWithin)
			local hideArm = if hideHead and ownPhone then av.phoneSide else 0
			applyHidden(av, hideHead, hideArm)

			local phoneShown = av.phoneW >= DA.PhoneShowsAt and hideArm == 0
			if phoneShown ~= av.phoneShown then
				av.phoneShown = phoneShown
				av.phone.Transparency = if phoneShown then 0 else 1
				av.screen.Transparency = if phoneShown then 0 else 1
			end
			if phoneShown then
				table.insert(moveParts, av.phone)
				table.insert(moveCFrames, rootCF * av.phoneLocal[av.phoneSide])
				table.insert(moveParts, av.screen)
				table.insert(moveCFrames, rootCF * av.screenLocal[av.phoneSide])
			end
			local cabin = cabins[car]
			local wheelShown = DA.ShowWheel and not av.passenger and not usesFp and cabin ~= nil and not cabin.hasWheel
			if wheelShown ~= av.wheelShown then
				av.wheelShown = wheelShown
				av.wheel.Transparency = if wheelShown then 0 else 1
			end
			if wheelShown then
				table.insert(moveParts, av.wheel)
				table.insert(moveCFrames, rootCF * av.wheelLocal)
			end
		end
	end
	if #moveParts > 0 then
		workspace:BulkMoveTo(moveParts, moveCFrames, Enum.BulkMoveMode.FireCFrameChanged)
	end
end

local function teardown()
	for who in avatars do
		removeAvatar(who)
	end
	for car in glassOn do
		restoreGlass(car)
	end
	table.clear(cabins)
end

-- Never leave a broken frame running: copies removed, glass put back, one warning.
local function guarded(fn: (number) -> ())
	return function(dt: number)
		if broken then
			return
		end
		local ok, err = pcall(fn, dt)
		if not ok then
			warn("[RoadRage] Driver avatars turned off after an error: " .. tostring(err))
			broken = true
			pcall(teardown)
		end
	end
end

function DriverAvatar.start(ctx)
	controllers = ctx
	if not DA or not DA.Enabled then
		return
	end
	local made = Instance.new("Folder")
	made.Name = "RoadRageDriverAvatars" -- made on this device, so it and everything in it stay here
	made.Parent = workspace
	folder = made

	local function watchPlayer(who: Player)
		who.CharacterAppearanceLoaded:Connect(function(character: Model)
			appearanceReady[character] = true
			nextScan = 0
		end)
	end
	Players.PlayerAdded:Connect(watchPlayer)
	for _, who in Players:GetPlayers() do
		watchPlayer(who)
	end
	Players.PlayerRemoving:Connect(function(who: Player)
		removeAvatar(who)
		retryAt[who] = nil
	end)

	local CAMERA = Enum.RenderPriority.Camera.Value
	-- Camera - 2: before first person's step, so it never records our glass as the original.
	RunService:BindToRenderStep("RoadRageDriverAvatarGlass", CAMERA - 2, guarded(function()
		updateGlass()
	end))
	-- Camera + 5: after every camera step (first person's wheel is placed at Camera + 2).
	RunService:BindToRenderStep("RoadRageDriverAvatars", CAMERA + 5, guarded(step))
end

return DriverAvatar
