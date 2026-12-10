--[[ The crates on the CRATES tab: one design per crate tier, built from plain parts for a ViewportFrame.

	  Commuter    a wooden shipping crate with steel corners and a traffic cone left on the lid
	  RushHour    a blue road case with a hazard-striped band, latches and an amber beacon
	  Turbo       a low purple case with a chrome turbo fan on the front and neon stripes
	  Gold        a treasure chest with a rounded lid, gold bands, gems and light leaking from the seam
	  GreenLight  a dark crate wearing a traffic light, only the green lamp lit

	Any other tier gets the plain crate in its own colour, so a new tier in Config.Collection.Crates
	needs nothing here to show up (a design is optional polish).

	Every design faces -Z (the camera looks at the front and the left side) and fits in about
	4.4 x 3.6 x 4.4 studs round the origin. Nothing here is a real game object: the parts live only
	inside the viewport, are anchored, and never touch the world. ]]
local CrateArt = {}

local rgb = Color3.fromRGB
local M = Enum.Material

local function lighten(color: Color3, amount: number): Color3
	return color:Lerp(Color3.new(1, 1, 1), amount)
end

local function darken(color: Color3, amount: number): Color3
	return color:Lerp(Color3.new(0, 0, 0), amount)
end

-- A part maker bound to one model. `cf` may be a Vector3 (a position) or a CFrame.
local function maker(model: Model)
	return function(size: Vector3, cf: any, color: Color3, material: Enum.Material?, shape: Enum.PartType?, className: string?)
		local p = Instance.new(className or "Part") :: BasePart
		if shape and p:IsA("Part") then
			p.Shape = shape
		end
		p.Anchored, p.CanCollide, p.CanQuery, p.CanTouch, p.CastShadow = true, false, false, false, false
		p.Size = size
		p.CFrame = if typeof(cf) == "Vector3" then CFrame.new(cf) else cf
		p.Color = color
		p.Material = material or M.SmoothPlastic
		p.TopSurface, p.BottomSurface = Enum.SurfaceType.Smooth, Enum.SurfaceType.Smooth
		p.Parent = model
		return p
	end
end

-- Cylinders in Roblox run along X: these turn one to stand up (Y) or face the camera (Z).
local UPRIGHT = CFrame.Angles(0, 0, math.pi / 2)
local FACING = CFrame.Angles(0, math.pi / 2, 0)

-- Thin bars along the twelve edges of a box centred at `centre`.
local function edges(part, centre: Vector3, size: Vector3, thickness: number, color: Color3, material: Enum.Material?)
	local h = size / 2
	for _, a in { -1, 1 } do
		for _, b in { -1, 1 } do
			part(Vector3.new(size.X + thickness, thickness, thickness), centre + Vector3.new(0, a * h.Y, b * h.Z), color, material)
			part(Vector3.new(thickness, size.Y + thickness, thickness), centre + Vector3.new(a * h.X, 0, b * h.Z), color, material)
			part(Vector3.new(thickness, thickness, size.Z + thickness), centre + Vector3.new(a * h.X, b * h.Y, 0), color, material)
		end
	end
end

local DESIGNS = {}

-- The plain crate the book had before: a box, a lid, corner posts and a bright badge.
local function plain(part, color: Color3)
	part(Vector3.new(4, 3.2, 4), Vector3.zero, darken(color, 0.35))
	part(Vector3.new(4.4, 0.7, 4.4), Vector3.new(0, 1.8, 0), color)
	part(Vector3.new(4.3, 0.5, 4.3), Vector3.new(0, -1.65, 0), darken(color, 0.55))
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			part(Vector3.new(0.55, 3.2, 0.55), Vector3.new(sx * 1.9, 0, sz * 1.9), darken(color, 0.6))
		end
	end
	part(Vector3.new(1.2, 1.2, 0.3), Vector3.new(0, 0.1, -2.05), lighten(color, 0.55), M.Neon)
	part(Vector3.new(0.3, 1.2, 1.2), Vector3.new(-2.05, 0.1, 0), lighten(color, 0.55), M.Neon)
end

-- Commuter: the everyday crate. Pine planks, a frame and a brace on each side, steel corners in the
-- tier's colour, and a traffic cone somebody left on top.
function DESIGNS.Commuter(part, color: Color3)
	local wood, board = rgb(196, 146, 92), rgb(150, 104, 62)
	part(Vector3.new(4, 3, 4), Vector3.zero, wood, M.WoodPlanks)
	-- Each visible side: a frame of boards and a diagonal brace. `face` turns the front's layout to a side.
	for _, face in { CFrame.new(), CFrame.Angles(0, -math.pi / 2, 0), CFrame.Angles(0, math.pi / 2, 0) } do
		local function onFace(size: Vector3, x: number, y: number, roll: number?)
			part(size, face * CFrame.new(x, y, -2.06) * CFrame.Angles(0, 0, roll or 0), board, M.Wood)
		end
		onFace(Vector3.new(4.1, 0.5, 0.2), 0, 1.25)
		onFace(Vector3.new(4.1, 0.5, 0.2), 0, -1.25)
		onFace(Vector3.new(0.5, 2.1, 0.2), -1.8, 0)
		onFace(Vector3.new(0.5, 2.1, 0.2), 1.8, 0)
		onFace(Vector3.new(0.42, 3.4, 0.16), 0, 0, math.rad(-58))
	end
	-- Lid slats.
	for i = -1.5, 1.5, 1 do
		part(Vector3.new(4.06, 0.14, 0.82), Vector3.new(0, 1.54, i), board, M.Wood)
	end
	-- Steel corner caps in the tier's colour.
	for _, sx in { -1, 1 } do
		for _, sy in { -1, 1 } do
			for _, sz in { -1, 1 } do
				part(Vector3.new(0.62, 0.62, 0.62), Vector3.new(sx * 1.84, sy * 1.34, sz * 1.84), color, M.Metal)
			end
		end
	end
	-- The cone: a square foot and stacked cylinders, orange with a white band.
	local orange, white = rgb(255, 118, 24), rgb(245, 245, 245)
	local base = Vector3.new(0.7, 1.68, -0.4)
	part(Vector3.new(1.3, 0.14, 1.3), base, orange)
	local stack = { { 0.42, 1.0, orange }, { 0.34, 0.8, white }, { 0.36, 0.6, orange }, { 0.3, 0.42, white }, { 0.26, 0.26, orange } }
	local y = base.Y + 0.07
	for _, ring in stack do
		local height, width, tint = ring[1], ring[2], ring[3]
		part(Vector3.new(height, width, width), CFrame.new(base.X, y + height / 2, base.Z) * UPRIGHT, tint, M.SmoothPlastic, Enum.PartType.Cylinder)
		y += height
	end
end

-- Rush Hour: a blue flight case with aluminium edges, a hazard band, latches and an amber beacon.
function DESIGNS.RushHour(part, color: Color3)
	local size = Vector3.new(4.2, 2.8, 3.6)
	part(size, Vector3.zero, darken(color, 0.15), M.DiamondPlate)
	edges(part, Vector3.zero, size, 0.24, rgb(206, 212, 222), M.Metal)
	-- The band: black all round, yellow slashes on the two sides the camera sees.
	local yellow, black = rgb(255, 204, 0), rgb(24, 24, 28)
	part(Vector3.new(size.X + 0.04, 0.7, size.Z + 0.04), Vector3.new(0, -0.15, 0), black)
	for x = -1.75, 1.75, 0.5 do
		part(Vector3.new(0.22, 0.55, 0.05), CFrame.new(x, -0.15, -size.Z / 2 - 0.05) * CFrame.Angles(0, 0, math.rad(32)), yellow)
	end
	for z = -1.45, 1.45, 0.5 do
		part(Vector3.new(0.05, 0.55, 0.22), CFrame.new(-size.X / 2 - 0.05, -0.15, z) * CFrame.Angles(math.rad(32), 0, 0), yellow)
	end
	-- Latches and a handle.
	for _, x in { -1.25, 1.25 } do
		part(Vector3.new(0.55, 0.62, 0.16), Vector3.new(x, 0.85, -size.Z / 2 - 0.06), rgb(220, 224, 232), M.Metal)
	end
	part(Vector3.new(1.5, 0.18, 0.3), Vector3.new(0, 1.85, 0.6), black)
	part(Vector3.new(0.18, 0.4, 0.3), Vector3.new(-0.66, 1.62, 0.6), black)
	part(Vector3.new(0.18, 0.4, 0.3), Vector3.new(0.66, 1.62, 0.6), black)
	-- The beacon on the front corner of the lid.
	part(Vector3.new(0.25, 0.9, 0.9), CFrame.new(-1.0, 1.52, -0.7) * UPRIGHT, black, M.SmoothPlastic, Enum.PartType.Cylinder)
	part(Vector3.new(0.78, 0.78, 0.78), Vector3.new(-1.0, 1.9, -0.7), rgb(255, 168, 28), M.Neon, Enum.PartType.Ball)
	local glass = part(Vector3.new(0.95, 0.95, 0.95), Vector3.new(-1.0, 1.9, -0.7), rgb(255, 220, 150), M.Glass, Enum.PartType.Ball)
	glass.Transparency = 0.6
end

-- Turbo: low and fast. A dark purple case with a chamfered nose, a chrome turbo fan on the front,
-- neon stripes on the lid and side vents.
function DESIGNS.Turbo(part, color: Color3)
	local body, chrome, dark = darken(color, 0.55), rgb(214, 218, 228), rgb(18, 16, 26)
	local glow = lighten(color, 0.25)
	part(Vector3.new(4.2, 2.3, 3.6), Vector3.new(0, -0.35, 0), body, M.Metal)
	-- Lid, then a wedge along its front edge so the nose slopes down into the fan.
	part(Vector3.new(4.2, 0.5, 2.8), Vector3.new(0, 1.05, 0.4), body, M.Metal)
	part(Vector3.new(4.2, 0.5, 0.8), Vector3.new(0, 1.05, -1.4), body, M.Metal, nil, "WedgePart")
	-- Neon racing stripes over the lid and down the nose.
	for _, x in { -0.75, 0.75 } do
		part(Vector3.new(0.26, 0.06, 2.8), Vector3.new(x, 1.32, 0.4), glow, M.Neon)
	end
	part(Vector3.new(3.9, 0.1, 0.06), Vector3.new(0, -1.25, -1.82), glow, M.Neon)
	part(Vector3.new(0.06, 0.1, 3.3), Vector3.new(-2.12, -1.25, 0), glow, M.Neon)
	-- The turbo: a chrome ring, a dark throat, six blades and a hub.
	local fan = Vector3.new(0, -0.25, -1.86)
	part(Vector3.new(0.34, 1.9, 1.9), CFrame.new(fan) * FACING, chrome, M.Metal, Enum.PartType.Cylinder)
	part(Vector3.new(0.36, 1.5, 1.5), CFrame.new(fan + Vector3.new(0, 0, -0.01)) * FACING, dark, M.SmoothPlastic, Enum.PartType.Cylinder)
	for k = 0, 5 do
		local turn = CFrame.Angles(0, 0, k * math.pi / 3)
		part(Vector3.new(0.2, 0.62, 0.05), CFrame.new(fan + Vector3.new(0, 0, -0.2)) * turn * CFrame.new(0, 0.36, 0) * CFrame.Angles(0, math.rad(25), 0),
			chrome, M.Metal)
	end
	part(Vector3.new(0.42, 0.42, 0.42), fan + Vector3.new(0, 0, -0.22), glow, M.Neon, Enum.PartType.Ball)
	-- Vents on the side the camera sees, and black feet.
	for i = 0, 2 do
		part(Vector3.new(0.06, 0.14, 1.7), Vector3.new(-2.12, 0.15 - i * 0.36, 0.2), dark)
	end
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			part(Vector3.new(0.6, 0.2, 0.6), Vector3.new(sx * 1.7, -1.58, sz * 1.4), dark)
		end
	end
end

-- Gold: a treasure chest. Dark wood, a rounded lid, gold bands and corners, a lock, gems, gold light
-- leaking out of the seam and a few coins spilled in front.
function DESIGNS.Gold(part, color: Color3)
	local wood, gold, bright = rgb(92, 54, 30), color, lighten(color, 0.45)
	part(Vector3.new(4.2, 2.2, 3), Vector3.new(0, -0.5, 0), wood, M.Wood)
	-- A cylinder runs along X, which is what a chest lid wants: no turn needed. Its lower half is inside the box.
	part(Vector3.new(4.2, 3, 3), Vector3.new(0, 0.6, 0), wood, M.Wood, Enum.PartType.Cylinder)
	for _, x in { -1.55, 0, 1.55 } do
		part(Vector3.new(0.34, 3.12, 3.12), Vector3.new(x, 0.6, 0), gold, M.Metal, Enum.PartType.Cylinder)
		part(Vector3.new(0.34, 2.22, 3.06), Vector3.new(x, -0.5, 0), gold, M.Metal)
	end
	-- The seam glows: a thin bright band right where the lid meets the box.
	part(Vector3.new(4.24, 0.09, 3.04), Vector3.new(0, 0.62, 0), rgb(255, 236, 150), M.Neon)
	-- Base trim and the lock plate with its keyhole.
	part(Vector3.new(4.34, 0.24, 3.14), Vector3.new(0, -1.5, 0), gold, M.Metal)
	part(Vector3.new(0.9, 1.0, 0.16), Vector3.new(0, 0.25, -1.56), gold, M.Metal)
	part(Vector3.new(0.18, 0.36, 0.05), Vector3.new(0, 0.18, -1.66), rgb(20, 14, 10))
	-- Gems: a big red one on the lid's front, small ones on the side bands.
	part(Vector3.new(0.5, 0.5, 0.5), Vector3.new(0, 1.66, -1.1), rgb(255, 60, 90), M.Neon, Enum.PartType.Ball)
	part(Vector3.new(0.32, 0.32, 0.32), Vector3.new(-1.55, -0.5, -1.56), rgb(80, 170, 255), M.Neon, Enum.PartType.Ball)
	part(Vector3.new(0.32, 0.32, 0.32), Vector3.new(1.55, -0.5, -1.56), rgb(90, 255, 160), M.Neon, Enum.PartType.Ball)
	part(Vector3.new(0.32, 0.32, 0.32), Vector3.new(-2.12, -0.5, 0), rgb(255, 60, 90), M.Neon, Enum.PartType.Ball)
	-- Coins lying in front.
	for _, spot in { Vector3.new(-1.3, -1.56, -2.0), Vector3.new(-0.6, -1.56, -2.3), Vector3.new(0.9, -1.56, -2.05), Vector3.new(-1.0, -1.42, -2.15) } do
		part(Vector3.new(0.12, 0.7, 0.7), CFrame.new(spot) * UPRIGHT, bright, M.Metal, Enum.PartType.Cylinder)
	end
end

-- Green Light: Season 1's limited crate. Near black with green edges, a traffic light on the front
-- with only the green lamp lit, and a green "go" chevron on the side.
function DESIGNS.GreenLight(part, color: Color3)
	local size = Vector3.new(4, 3, 3.6)
	part(size, Vector3.zero, rgb(26, 32, 30), M.Metal)
	edges(part, Vector3.zero, size, 0.2, darken(color, 0.2), M.Metal)
	-- Neon along the lid's edges.
	part(Vector3.new(size.X, 0.08, 0.08), Vector3.new(0, size.Y / 2 + 0.12, -size.Z / 2), color, M.Neon)
	part(Vector3.new(0.08, 0.08, size.Z), Vector3.new(-size.X / 2, size.Y / 2 + 0.12, 0), color, M.Neon)
	-- The traffic light: a yellow housing, three lamps with visors. Only green is on.
	local housing = Vector3.new(0, 0, -size.Z / 2 - 0.22)
	part(Vector3.new(1.3, 2.7, 0.4), housing, rgb(240, 196, 30), M.SmoothPlastic)
	local lamps = { { 0.82, rgb(110, 24, 24), M.SmoothPlastic }, { 0, rgb(110, 84, 20), M.SmoothPlastic }, { -0.82, rgb(80, 255, 140), M.Neon } }
	for _, lamp in lamps do
		local y = lamp[1]
		part(Vector3.new(0.12, 0.66, 0.66), CFrame.new(housing + Vector3.new(0, y, -0.2)) * FACING, lamp[2], lamp[3], Enum.PartType.Cylinder)
		part(Vector3.new(0.8, 0.07, 0.34), housing + Vector3.new(0, y + 0.4, -0.36), rgb(20, 20, 20))
	end
	-- The chevron on the left side, pointing forward (toward -Z): go.
	for _, sign in { -1, 1 } do
		part(Vector3.new(0.06, 0.22, 1.25), CFrame.new(-size.X / 2 - 0.06, sign * 0.36, 0.1) * CFrame.Angles(math.rad(-sign * 32), 0, 0), color, M.Neon)
	end
end

--[[ Builds tier `tierId`'s crate into a new Model parented to `viewport` and returns the model.
	`color` is the tier's colour from Config. ]]
function CrateArt.build(viewport: Instance, tierId: string, color: Color3): Model
	local model = Instance.new("Model")
	model.Name = "Crate"
	local part = maker(model)
	local design = DESIGNS[tierId]
	local ok = design ~= nil and pcall(design, part, color)
	if not ok then
		-- No design, or one that broke: the plain crate, never an empty card.
		model:ClearAllChildren()
		plain(part, color)
	end
	model.Parent = viewport
	return model
end

--[[ Where the camera sits for `angle` (radians round the crate, 0 = the book's usual front-left
	view) and `bob` (studs up and down), looking at the crate's middle. ]]
local DISTANCE = 12.6
function CrateArt.aim(camera: Camera, angle: number, bob: number?)
	local base = math.atan2(-8.2, -10.3) + angle
	local focus = Vector3.new(0, 0.15 + (bob or 0), 0)
	local flat = DISTANCE * 0.86
	camera.CFrame = CFrame.lookAt(focus + Vector3.new(math.sin(base) * flat, DISTANCE * 0.42, math.cos(base) * flat), focus)
end

return CrateArt
