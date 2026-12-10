--[[
	StreetKnockdown: the cartoon knock-over for the people and animals in the roadside events
	(numbers: Config.World.Knockdown). A helper module, not a controller: RoadsideEventController
	asks it which car (if any) just drove into one of its actors, and hands it the actor to throw.

	Pillar: clip-able in 10 seconds. The cow is moseying down the shoulder, you swerve, and it
	cartwheels over your bonnet with a MOOOO!; a parade comes past and you plough through the
	marching band, trombones and all, then each one vanishes in a puff of smoke. The same comic
	tumble as the NPC cyclists (CyclistService), and the same rules: blocky, no blood, nobody gets
	hurt, a speech bubble and a poof (never a body that just disappears), and hitting one gives
	NOTHING (no score, cash, rage or challenge count), so it's never a reason to hunt them.

	Why it's local: roadside events are drawn on each device from the server clock and never go
	over the network, so their ragdolls can't either. Every device runs the same test against the
	same replicated player cars (workspace.RageCars, server-simulated, so their positions and
	velocities match everywhere), so everyone near sees the same car send the same cow flying, give
	or take a frame. The ragdoll itself is built from the actor's own parts, unanchored on this
	device (parts a client makes are simulated by that client), so it tumbles with real physics but
	can never push a car: a car is someone else's part to this device, and the hit test runs only on
	the car's own motion toward the actor (MinHitSpeed), so an actor walking into a parked car just
	ghosts through it, as before.
]]

local Debris = game:GetService("Debris")
local PhysicsService = game:GetService("PhysicsService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Sfx = require(Shared:WaitForChild("Sfx"))

local StreetKnockdown = {}

local K = Config.World.Knockdown or {}
-- Registered by RoadsideEventService: ragdoll parts never collide with each other (the joints
-- would fight) or with NPC cars. No group, no knockdowns (see enabled()).
StreetKnockdown.GROUP = "RoadRageStreetRagdoll"

local rng = Random.new()
local boxes = setmetatable({}, { __mode = "k" }) -- [car model] = { offset, half }, host cars don't change shape

export type Car = { model: Model, root: BasePart }

export type Spec = {
	parts: { BasePart }, -- every part of the actor
	core: BasePart, -- the torso / body everything hangs off
	sockets: { { any } }, -- { part, world point }: ball-socketed to the core there
	welds: { { BasePart } }, -- { part, to }: stays stuck to `to` (a hat on a head)
	car: Car, -- what hit it
	lines: { string }?, -- what it shouts (one at random)
	sound: string?, -- an extra Config.Sounds key (the cow's MOO)
	onGone: () -> (), -- called once the poof is over: hide it for good
}

-- On, and the server has made the ragdoll's collision group. Without the group the jointed
-- parts would push against each other and fly apart, so no knockdowns at all (an older server).
function StreetKnockdown.enabled(): boolean
	return K.Enabled == true and PhysicsService:IsCollisionGroupRegistered(StreetKnockdown.GROUP)
end

-- Every player car (host cars in workspace.RageCars) that's moving, with its root part.
function StreetKnockdown.cars(): { Car }
	local list = {}
	local folder = workspace:FindFirstChild("RageCars")
	if not folder then
		return list
	end
	for _, model in folder:GetChildren() do
		if model:IsA("Model") then
			local root = model.PrimaryPart
			if root and root.AssemblyLinearVelocity.Magnitude >= (K.MinHitSpeed or 6) then
				table.insert(list, { model = model, root = root })
			end
		end
	end
	return list
end

local function inCar(car: Car, point: Vector3, margin: number): boolean
	local box = boxes[car.model]
	if not box then
		local boxCFrame, size = car.model:GetBoundingBox()
		box = { offset = car.root.CFrame:ToObjectSpace(boxCFrame), half = size / 2 }
		boxes[car.model] = box
	end
	local localPoint = (car.root.CFrame * box.offset):PointToObjectSpace(point)
	local half = box.half
	return math.abs(localPoint.X) <= half.X + margin and math.abs(localPoint.Z) <= half.Z + margin and math.abs(localPoint.Y) <= half.Y + 2.5
end

-- The car that just drove into `point` (an actor's middle), or nil. Only the car's own motion
-- toward the point counts, so a cow wandering into a stopped car ghosts through it.
function StreetKnockdown.hitBy(point: Vector3, cars: { Car }): Car?
	local range = K.CheckRange or 40
	for _, car in cars do
		local offset = point - car.root.Position
		if offset.Magnitude <= range and inCar(car, point, K.HitMargin or 0.6) then
			local toward = Vector3.new(offset.X, 0, offset.Z)
			local closing = if toward.Magnitude > 0.1 then car.root.AssemblyLinearVelocity:Dot(toward.Unit) else 0
			if closing >= (K.MinHitSpeed or 6) then
				return car
			end
		end
	end
	return nil
end

local function bubble(core: BasePart, text: string, seconds: number)
	local gui = Instance.new("BillboardGui")
	gui.Name = "KnockBubble"
	gui.Size = UDim2.fromOffset(150, 44)
	gui.StudsOffsetWorldSpace = Vector3.new(0, 3.5, 0)
	gui.MaxDistance = 160
	gui.AlwaysOnTop = true
	gui.Adornee = core
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.new(1, 1, 1)
	label.BackgroundTransparency = 0.05
	label.TextColor3 = Color3.fromRGB(20, 20, 25)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.4, 0)
	corner.Parent = label
	gui.Parent = core
	Debris:AddItem(gui, seconds)
end

-- The cartoon exit, as the cyclists do it: a puff of smoke swells where it lies while its parts
-- fade out. A body that just vanished would read as something darker; a POOF reads as a cartoon.
local function poof(spec: Spec)
	if not spec.core:IsDescendantOf(workspace) then
		spec.onGone() -- the event already ended (or was hidden): nothing left to puff
		return
	end
	local seconds = K.PoofSeconds or 0.6
	local centre = if spec.core.Parent then spec.core.Position else spec.parts[1].Position
	local cloud = Instance.new("Model")
	cloud.Name = "KnockPoof"
	local grow = TweenInfo.new(seconds, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	for _ = 1, 5 do
		local puff = Instance.new("Part")
		puff.Name = "Puff"
		puff.Shape = Enum.PartType.Ball
		puff.Anchored = true
		puff.CanCollide = false
		puff.CanTouch = false
		puff.CanQuery = false
		puff.CastShadow = false
		puff.Material = Enum.Material.SmoothPlastic
		puff.Color = Color3.fromRGB(245, 245, 245)
		puff.Transparency = 0.1
		puff.Size = Vector3.one * rng:NextNumber(2, 3.5)
		puff.Position = centre + Vector3.new(rng:NextNumber(-1.5, 1.5), rng:NextNumber(0, 1.5), rng:NextNumber(-1.5, 1.5))
		puff.Parent = cloud
		TweenService:Create(puff, grow, { Size = Vector3.one * rng:NextNumber(6, 9), Transparency = 1 }):Play()
	end
	cloud.Parent = workspace
	Debris:AddItem(cloud, seconds + 1)
	local fade = TweenInfo.new(seconds * 0.6, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	for _, part in spec.parts do
		if part.Parent then
			TweenService:Create(part, fade, { Transparency = 1 }):Play()
		end
	end
	bubble(spec.core, "💨 POOF!", seconds)
	task.delay(seconds, spec.onGone)
end

-- Throws the actor: welds and sockets, the parts let go, the car's momentum sends them flying.
function StreetKnockdown.knock(spec: Spec)
	local core = spec.core
	local group = StreetKnockdown.GROUP -- (enabled() checked it's registered)
	local density = K.Density or 0.35
	-- Joints first, while everything still stands where the builder posed it.
	for _, socket in spec.sockets do
		local part, point = socket[1] :: BasePart, socket[2] :: Vector3
		local a0 = Instance.new("Attachment")
		a0.CFrame = CFrame.new(core.CFrame:PointToObjectSpace(point))
		a0.Parent = core
		local a1 = Instance.new("Attachment")
		a1.CFrame = CFrame.new(part.CFrame:PointToObjectSpace(point))
		a1.Parent = part
		local joint = Instance.new("BallSocketConstraint")
		joint.Attachment0 = a0
		joint.Attachment1 = a1
		joint.Parent = part
	end
	for _, pair in spec.welds do
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = pair[2]
		weld.Part1 = pair[1]
		weld.Parent = pair[1]
	end

	local car = spec.car
	local carVelocity = car.root.AssemblyLinearVelocity
	local away = core.Position - car.root.Position
	away = Vector3.new(away.X, 0, away.Z)
	away = if away.Magnitude > 0.1 then away.Unit else car.root.CFrame.RightVector
	local fling = carVelocity * (K.CarCarry or 0.6) + away * (K.Push or 30) + Vector3.yAxis * (K.Up or 55)
	local spin = K.Spin or 10
	for _, part in spec.parts do
		part.CanCollide = false
		part.CollisionGroup = group
		part.Massless = false
		part.CustomPhysicalProperties = PhysicalProperties.new(density, 0.6, 0.3)
		part.Anchored = false
	end
	for _, part in spec.parts do
		part.AssemblyLinearVelocity = fling + Vector3.new(rng:NextNumber(-3, 3), rng:NextNumber(-2, 2), rng:NextNumber(-3, 3))
		part.AssemblyAngularVelocity = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) * spin
	end
	-- Collide once the parts are clear of the car (they start inside its box). They land on the
	-- road and roll; a car can't be pushed by them (it isn't this device's to move).
	task.delay(K.CollideDelay or 0.2, function()
		for _, part in spec.parts do
			if part.Parent then
				part.CanCollide = true
			end
		end
	end)

	-- A cartoon slide whistle (the cyclists' sound), plus the cow's own MOO pitched up.
	Sfx.play("CyclistHit", core, { range = 120, lifetime = 5, pitch = 0.95 + rng:NextNumber() * 0.15 })
	if spec.sound then
		Sfx.play(spec.sound, core, { range = 160, lifetime = 5, pitch = 1.25 })
	end
	local lines = spec.lines
	local down = K.DownSeconds or 2.5
	bubble(core, if lines and #lines > 0 then lines[rng:NextInteger(1, #lines)] else "💫 WHOA!", down)
	task.delay(down, poof, spec)
end

return StreetKnockdown
