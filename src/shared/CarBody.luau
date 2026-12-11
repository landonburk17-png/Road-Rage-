--[[ Visible bodywork for the garage collection. Local -Z is the nose.
	The same geometry is built in a ViewportFrame (no root) or welded to the host's invisible chassis.

	Collection cars are data: CarBlueprints.luau lists every part of a body style with a ROLE, and this
	module turns a role into a colour and material using the car's paint, accent and finish from
	CarCatalog. So a new car that reuses a body is one catalog row, and a new body is designed and
	previewed in tools/car-preview (no Studio needed) and never written here by hand.

	Rarity shows on the road: Epic cars get a neon underglow, Legendary cars add a light and sparkles,
	so a rare car is recognisable from the next lane.

	A body can also be a real mesh model (CarModels.luau). The server prepares those once
	(Services/CarModelLoader) and puts them in ReplicatedStorage; when a car has one, `build` clones it
	instead of the blueprint and paints the parts the loader marked as bodywork. The blueprint stays
	as the fallback and still sets the car's collision box, underglow and seats. ]]
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Blueprints = require(script.Parent.CarBlueprints)
local CarModels = require(script.Parent.CarModels)

local CarBody = {}

local GROUND = -0.93 -- the road, relative to the chassis centre (the same number as tools/car-preview)
CarBody.GROUND = GROUND

-- Fixed colours for the roles that don't follow the car's paint.
local ROLE_COLORS = {
	dark = Color3.fromRGB(29, 33, 46),
	glass = Color3.fromRGB(32, 48, 60),
	chrome = Color3.fromRGB(211, 218, 226),
	light = Color3.fromRGB(255, 246, 208),
	tail = Color3.fromRGB(242, 58, 62),
	tire = Color3.fromRGB(21, 23, 28),
	rim = Color3.fromRGB(190, 205, 216),
	white = Color3.fromRGB(244, 241, 230),
	amber = Color3.fromRGB(255, 176, 46),
	red = Color3.fromRGB(226, 54, 47),
	seat = Color3.fromRGB(58, 42, 34),
	cone = Color3.fromRGB(217, 163, 94),
}
local NEON = { light = true, tail = true, amber = true, glow = true }
-- Reflectance by role: chrome and glass catch the sky, rubber doesn't.
local ROLE_REFLECTANCE = { chrome = 0.45, rim = 0.3, glass = 0.3 }
-- Paint finishes (CarCatalog `finish`): { material, reflectance }.
local FINISHES = {
	Matte = { Enum.Material.SmoothPlastic, 0 },
	Gloss = { Enum.Material.SmoothPlastic, 0.1 },
	Metallic = { Enum.Material.SmoothPlastic, 0.22 },
	Pearl = { Enum.Material.SmoothPlastic, 0.32 },
	Chrome = { Enum.Material.SmoothPlastic, 0.55 },
	Gold = { Enum.Material.SmoothPlastic, 0.42 },
}
CarBody.FINISHES = FINISHES -- read by CarMods (customization) for the Finish slot
local SMALL = 1.1 -- parts with no side longer than this cast no shadow (door handles, lamps)

-- The colour of a car's "glow" parts (neon strips, a lit grille, the underglow). Neon is only as bright
-- as its colour: a dark trim accent (Gold Rush's checkers) would make a black plate, so those cars glow
-- in their paint colour instead.
local function glowColor(spec): Color3
	local accent = spec.accent
	return if math.max(accent.R, accent.G, accent.B) < 0.5 then spec.color else accent
end

-- Gives one part of a mesh model the look a blueprint part of `role` has, so a model whose parts are
-- named by role (CarModels `roles`, the artist brief's names) gets dark tyres, tinted glass and lit
-- lamps without anyone fixing it by hand in Studio. Paint and accent are only marked, and glow only
-- made neon: `build` colours them per car. A textured part keeps its texture and only learns its role
-- (CarMods still tints glass and recolours rims by it). CarModelLoader calls this once per template,
-- at server start.
function CarBody.styleRole(part: BasePart, role: string)
	part:SetAttribute("Role", role)
	if role == "paint" or role == "accent" then
		return
	end
	if part:FindFirstChildWhichIsA("SurfaceAppearance") or (part:IsA("MeshPart") and part.TextureID ~= "") then
		return
	end
	part.Color = ROLE_COLORS[role] or ROLE_COLORS.dark
	part.Material = if NEON[role] then Enum.Material.Neon else Enum.Material.SmoothPlastic
	part.Reflectance = ROLE_REFLECTANCE[role] or 0
end

-- The prepared mesh model for a car, if the server has one ready: the car's own, else its body's.
function CarBody.template(spec)
	local folder = ReplicatedStorage:FindFirstChild(CarModels.Folder)
	if not folder or not spec then
		return nil
	end
	return (spec.id and folder:FindFirstChild(spec.id)) or (spec.body and folder:FindFirstChild(spec.body)) or nil
end

-- Builds the body for `spec` (a CarCatalog row) into `model`. With `root` (the host chassis) every
-- part is welded to it and the rarity effects are added; without it the parts are anchored at the
-- origin for a ViewportFrame.
-- `opts` (optional, used by the NPC traffic, which dresses its cars in the same bodies):
--   scale   every size and position times this (NPC cars are a little bigger than players' cars)
--   offset  CFrame from the root to the body's own centre (a truck's cab sits ahead of its root)
--   keep    function(row) -> boolean: false leaves that blueprint part out (fewer parts per car)
--   each    function(piece, row, flip): called for every part built, to rename or recolour it
--           (`row` is nil for the parts of a mesh model)
--   mesh    false: always the part-built body, even when a mesh model is ready
--   props   false: leaves out a mesh model's props (parts named "_Prop_": the taxi's roof sign, racing
--           stripes; CarModels.isProp), as `keep` does for blueprint parts
-- ⚡ A power (CarCatalog `power`) is drawn as its item, not a car, in the row's colours: the Laser
-- Blaster is a chunky toy ray gun about as long as a small car, nose (the emitter) toward -Z; the
-- Bomb is a cartoon bomb (a round body, a cap and a lit fuse); the Oil Cannon a stubby cannon on two
-- wheels with an oil drum on the back, dripping from the muzzle. Only the book, the crate reveal and
-- other views build them: a power is never driven.
local function buildPower(model, spec, root, opts)
	local scale = (opts and opts.scale) or 1
	local origin = if root then root.CFrame else CFrame.identity
	if opts and opts.offset then
		origin *= opts.offset
	end
	local paint = spec.color or Color3.fromRGB(232, 44, 60)
	local glow = spec.accent or Color3.fromRGB(90, 240, 255)
	local dark = ROLE_COLORS.dark
	local function piece(name, shape, size, cframe, color, material)
		local part = Instance.new("Part")
		part.Name = name
		part.Shape = shape
		part.Size = size * scale
		part.CFrame = origin * CFrame.new(cframe.Position * scale) * cframe.Rotation
		part.Color = color
		part.Material = material or Enum.Material.SmoothPlastic
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = false
		part.Massless = true
		part.Anchored = root == nil
		if root then
			local weld = Instance.new("WeldConstraint")
			weld.Part0, weld.Part1, weld.Parent = root, part, part
		end
		part.Parent = model
		return part
	end
	local BLOCK, BALL, CYL = Enum.PartType.Block, Enum.PartType.Ball, Enum.PartType.Cylinder
	local along = CFrame.Angles(0, math.rad(90), 0) -- a cylinder's axis is X: turn it to Z
	if spec.power == "Shield" then
		-- A force field generator: a chrome base, a glowing core and a see-through dome over it.
		piece("Base", CYL, Vector3.new(0.8, 4.6, 4.6), CFrame.new(0, 0.4, 0) * CFrame.Angles(0, 0, math.rad(90)), ROLE_COLORS.chrome, Enum.Material.Metal)
		piece("Ring", CYL, Vector3.new(0.3, 4.9, 4.9), CFrame.new(0, 0.85, 0) * CFrame.Angles(0, 0, math.rad(90)), glow, Enum.Material.Neon)
		piece("Core", BALL, Vector3.new(1.6, 1.6, 1.6), CFrame.new(0, 2, 0), glow, Enum.Material.Neon)
		piece("Mast", CYL, Vector3.new(1.2, 0.4, 0.4), CFrame.new(0, 1.3, 0) * CFrame.Angles(0, 0, math.rad(90)), paint, Enum.Material.Metal)
		local dome = piece("Dome", BALL, Vector3.new(5.6, 5.6, 5.6), CFrame.new(0, 1.2, 0), glow, Enum.Material.ForceField)
		dome.Transparency = 0.2
		return
	end
	if spec.power == "Oil" then
		-- An oil drum on its side, leaking a glossy puddle.
		local up = CFrame.Angles(0, 0, math.rad(90))
		piece("Puddle", CYL, Vector3.new(0.2, 7.5, 7.5), CFrame.new(0.6, 0.1, 0.3) * up, Color3.fromRGB(16, 16, 22), Enum.Material.Glass)
		piece("Sheen", CYL, Vector3.new(0.22, 3.2, 3.2), CFrame.new(1.6, 0.11, 1.1) * up, glow, Enum.Material.Glass)
		piece("Drum", CYL, Vector3.new(4.2, 2.8, 2.8), CFrame.new(-1.2, 1.4, -0.4) * CFrame.Angles(0, math.rad(25), 0), paint, Enum.Material.Metal)
		for _, x in { -2.6, 0.2 } do
			piece("Rib", CYL, Vector3.new(0.25, 2.95, 2.95), CFrame.new(-1.2, 1.4, -0.4) * CFrame.Angles(0, math.rad(25), 0) * CFrame.new(x + 1.2, 0, 0), glow, Enum.Material.Neon)
		end
		piece("Spill", BALL, Vector3.new(1.4, 0.6, 1.4), CFrame.new(0.9, 0.3, 0.6), Color3.fromRGB(16, 16, 22), Enum.Material.Glass)
		return
	end
	if spec.power == "OilCannon" then
		-- A stubby cannon on a carriage, muzzle (toward -Z) tipped up, an oil drum feeding it from the
		-- back, and a drip hanging off the muzzle over a little puddle.
		local up = CFrame.Angles(0, 0, math.rad(90)) -- a cylinder standing up
		local barrel = CFrame.new(0, 2.3, -0.7) * CFrame.Angles(math.rad(22), 0, 0) -- the barrel's middle, tipped up
		piece("Carriage", BLOCK, Vector3.new(2.4, 0.9, 3.8), CFrame.new(0, 1.05, 0.5), dark)
		for _, x in { -1.55, 1.55 } do
			piece("Wheel", CYL, Vector3.new(0.6, 2.3, 2.3), CFrame.new(x, 1.15, 0.7), dark)
			piece("Hub", CYL, Vector3.new(0.66, 0.9, 0.9), CFrame.new(x, 1.15, 0.7), ROLE_COLORS.chrome, Enum.Material.Metal)
		end
		piece("Barrel", CYL, Vector3.new(5, 1.5, 1.5), barrel * along, paint, Enum.Material.Metal)
		piece("Breech", BALL, Vector3.new(1.9, 1.9, 1.9), barrel * CFrame.new(0, 0, 2.5), paint, Enum.Material.Metal)
		for i = 0, 1 do
			piece("Band", CYL, Vector3.new(0.3, 1.7, 1.7), barrel * CFrame.new(0, 0, 0.9 - i * 1.6) * along, glow, Enum.Material.Neon)
		end
		piece("Muzzle", CYL, Vector3.new(0.5, 2, 2), barrel * CFrame.new(0, 0, -2.4) * along, ROLE_COLORS.chrome, Enum.Material.Metal)
		piece("Oil", CYL, Vector3.new(0.52, 1.3, 1.3), barrel * CFrame.new(0, 0, -2.42) * along, Color3.fromRGB(16, 16, 22), Enum.Material.Glass)
		piece("Drum", CYL, Vector3.new(1.9, 1.7, 1.7), CFrame.new(0, 2.45, 2.0) * up, Color3.fromRGB(40, 44, 52), Enum.Material.Metal)
		piece("Rib", CYL, Vector3.new(0.25, 1.8, 1.8), CFrame.new(0, 2.45, 2.0) * up, glow, Enum.Material.Neon)
		piece("Pipe", CYL, Vector3.new(1.1, 0.35, 0.35), CFrame.new(0, 2.8, 0.7) * along, ROLE_COLORS.chrome, Enum.Material.Metal)
		piece("Drip", BALL, Vector3.new(0.55, 0.9, 0.55), barrel * CFrame.new(0, -0.95, -2.3), Color3.fromRGB(16, 16, 22), Enum.Material.Glass)
		piece("Puddle", CYL, Vector3.new(0.15, 3.2, 3.2), CFrame.new(0.2, 0.08, -3.4) * up, Color3.fromRGB(16, 16, 22), Enum.Material.Glass)
		return
	end
	if spec.power == "Bomb" then
		local up = CFrame.Angles(0, 0, math.rad(90)) -- a cylinder standing up
		piece("Body", BALL, Vector3.new(4.6, 4.6, 4.6), CFrame.new(0, 1.6, 0), paint, Enum.Material.SmoothPlastic)
		piece("Shine", BALL, Vector3.new(1, 1, 1), CFrame.new(-1, 2.9, -1.3), Color3.fromRGB(235, 235, 245), Enum.Material.Neon)
		piece("Cap", CYL, Vector3.new(0.7, 1.7, 1.7), CFrame.new(0, 4, 0) * up, ROLE_COLORS.chrome, Enum.Material.Metal)
		piece("Fuse", CYL, Vector3.new(1.4, 0.3, 0.3), CFrame.new(0.35, 4.9, 0) * CFrame.Angles(0, 0, math.rad(60)), Color3.fromRGB(196, 160, 110))
		piece("Spark", BALL, Vector3.new(0.8, 0.8, 0.8), CFrame.new(0.75, 5.5, 0), glow, Enum.Material.Neon)
		piece("Band", CYL, Vector3.new(0.35, 4.95, 4.95), CFrame.new(0, 1.6, 0) * up, glow, Enum.Material.Neon)
		return
	end
	-- Body, a bulb at the back, and the barrel with glowing rings out to the emitter.
	piece("Body", CYL, Vector3.new(3.6, 1.7, 1.7), CFrame.new(0, 0.9, 0.4) * along, paint, Enum.Material.Metal)
	piece("Bulb", BALL, Vector3.new(2.3, 2.3, 2.3), CFrame.new(0, 0.9, 2.3), paint, Enum.Material.Metal)
	piece("Barrel", CYL, Vector3.new(2.6, 0.8, 0.8), CFrame.new(0, 0.9, -2.4) * along, ROLE_COLORS.chrome, Enum.Material.Metal)
	for i = 0, 2 do
		piece("Ring", CYL, Vector3.new(0.25, 1.15, 1.15), CFrame.new(0, 0.9, -1.5 - i * 0.75) * along, glow, Enum.Material.Neon)
	end
	piece("Emitter", BALL, Vector3.new(1, 1, 1), CFrame.new(0, 0.9, -3.8), glow, Enum.Material.Neon)
	-- Fins on the bulb, a scope on top, and the grip with its trigger under the body.
	piece("FinTop", BLOCK, Vector3.new(0.2, 1.1, 1.3), CFrame.new(0, 2.1, 2.4) * CFrame.Angles(math.rad(-20), 0, 0), glow, Enum.Material.Neon)
	piece("FinL", BLOCK, Vector3.new(1.1, 0.2, 1.3), CFrame.new(-1.15, 0.9, 2.4), dark)
	piece("FinR", BLOCK, Vector3.new(1.1, 0.2, 1.3), CFrame.new(1.15, 0.9, 2.4), dark)
	piece("Scope", CYL, Vector3.new(1.6, 0.5, 0.5), CFrame.new(0, 2, -0.2) * along, dark, Enum.Material.Metal)
	piece("Grip", BLOCK, Vector3.new(0.7, 1.9, 0.9), CFrame.new(0, -0.5, 1.1) * CFrame.Angles(math.rad(-15), 0, 0), dark)
	piece("Trigger", BLOCK, Vector3.new(0.25, 0.6, 0.25), CFrame.new(0, 0, 0.2), ROLE_COLORS.chrome, Enum.Material.Metal)
end

function CarBody.build(model, spec, root, opts)
	if spec.power then
		return buildPower(model, spec, root, opts)
	end
	local blueprint = Blueprints[spec.body]
	if not blueprint then
		warn("[RoadRage] No blueprint for car body " .. tostring(spec.body))
		return
	end
	local scale = (opts and opts.scale) or 1
	local origin = if root then root.CFrame else CFrame.identity
	if opts and opts.offset then
		origin *= opts.offset
	end
	local finish = FINISHES[spec.finish or "Gloss"] or FINISHES.Gloss
	local function fasten(piece)
		piece.Anchored = root == nil
		if root then
			local weld = Instance.new("WeldConstraint")
			weld.Part0, weld.Part1, weld.Parent = root, piece, piece
		end
		piece.Parent = model
	end
	local template = if opts and opts.mesh == false then nil else CarBody.template(spec)
	if template then
		local dropProps = opts and opts.props == false
		-- The template's parts already sit in the chassis frame, stripped and non-colliding.
		for _, part in template:GetChildren() do
			if part:IsA("BasePart") and not (dropProps and CarModels.isProp(part.Name)) then
				local piece = part:Clone()
				if scale ~= 1 then
					piece.Size = part.Size * scale
					piece.CFrame = origin * (CFrame.new(part.Position * scale) * part.CFrame.Rotation)
					local mesh = piece:FindFirstChildOfClass("SpecialMesh")
					if mesh and mesh.MeshType == Enum.MeshType.FileMesh then
						mesh.Scale *= scale -- a file mesh doesn't follow its part's size
					end
				else
					piece.CFrame = origin * part.CFrame
				end
				local role = part:GetAttribute("Role")
				if role == "paint" then
					piece.Color, piece.Material, piece.Reflectance = spec.color, finish[1], finish[2]
				elseif role == "accent" then
					piece.Color = spec.accent
				elseif role == "glow" then
					piece.Color = glowColor(spec)
				end
				fasten(piece)
				if opts and opts.each then
					opts.each(piece, nil, 1) -- no blueprint row: a part of the mesh model
				end
			end
		end
	end
	local function make(row, flip)
		local shape, role = row[2], row[3]
		local piece = Instance.new(if shape == "Wedge" then "WedgePart" else "Part")
		piece.Name = row[1]
		if shape == "Cyl" then
			piece.Shape = Enum.PartType.Cylinder
		elseif shape == "Ball" then
			piece.Shape = Enum.PartType.Ball
		end
		piece.Size = Vector3.new(row[7], row[8], row[9]) * scale
		-- The mirrored copy sits at -x with its yaw and roll reversed (the shapes are symmetric).
		piece.CFrame = origin
			* CFrame.new(row[4] * flip * scale, row[5] * scale, row[6] * scale)
			* CFrame.Angles(math.rad(row[10] or 0), math.rad((row[11] or 0) * flip), math.rad((row[12] or 0) * flip))
		if role == "paint" then
			piece.Color, piece.Material, piece.Reflectance = spec.color, finish[1], finish[2]
		else
			if role == "glow" then
				piece.Color = glowColor(spec)
			else
				piece.Color = if role == "accent" then spec.accent else ROLE_COLORS[role] or ROLE_COLORS.dark
			end
			piece.Material = if NEON[role] then Enum.Material.Neon else Enum.Material.SmoothPlastic
			piece.Reflectance = ROLE_REFLECTANCE[role] or 0
		end
		piece:SetAttribute("Role", role) -- CarMods (customization) repaints by role
		piece.TopSurface = Enum.SurfaceType.Smooth
		piece.BottomSurface = Enum.SurfaceType.Smooth
		piece.Massless = true
		piece.CanCollide = false
		piece.CanTouch = false
		piece.CanQuery = false
		piece.CastShadow = math.max(row[7], row[8], row[9]) > SMALL
		fasten(piece)
		if opts and opts.each then
			opts.each(piece, row, flip)
		end
		return piece
	end
	if not template then
		local keep = opts and opts.keep
		for _, row in blueprint.parts do
			if not keep or keep(row) then
				make(row, 1)
				if row[13] then
					make(row, -1)
				end
			end
		end
	end
	if spec.rarity == "Epic" or spec.rarity == "Legendary" then
		-- Open bodies (the hot rods) name a smaller footprint, so the slab stays hidden under the tub.
		local glow = make({
			"Underglow", "Box", "glow", 0, GROUND + 0.22, blueprint.glowZ or 0,
			blueprint.glowWidth or blueprint.width * 0.78, 0.06, blueprint.glowLength or blueprint.length * 0.7,
		}, 1)
		glow.CastShadow = false
		if root and spec.rarity == "Legendary" then
			local light = Instance.new("PointLight")
			light.Color, light.Range, light.Brightness, light.Shadows = glowColor(spec), 14, 1.4, false
			light.Parent = glow
			local sparkles = Instance.new("ParticleEmitter")
			sparkles.Texture = "rbxasset://textures/particles/sparkles_main.dds" -- ships with Roblox
			sparkles.Color = ColorSequence.new(glowColor(spec), Color3.new(1, 1, 1))
			sparkles.LightEmission = 0.8
			sparkles.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(1, 0) })
			sparkles.Lifetime = NumberRange.new(0.6, 1.1)
			sparkles.Rate = 9
			sparkles.Speed = NumberRange.new(1, 3)
			sparkles.SpreadAngle = Vector2.new(180, 180)
			sparkles.Parent = glow
		end
	end
end

-- Height over the chassis centre for the labels above a car: clear of the tallest part of the body
-- (Sweet Tooth's ice cream stands 6 studs up). The host's original cars keep their 3.8.
function CarBody.tagHeight(spec)
	local template = CarBody.template(spec)
	local roof = template and template:GetAttribute("Height")
	if type(roof) == "number" then
		return math.max(3.8, roof + 0.6)
	end
	local blueprint = spec and spec.body and Blueprints[spec.body]
	return math.max(3.8, if blueprint then blueprint.height + GROUND + 0.6 else 0)
end

-- Body length for a catalog row or one of the host's original car ids.
function CarBody.lengthOf(id, spec)
	return (spec and spec.length) or CarBody.legacyLength(id)
end

function CarBody.legacyLength(id)
	return if id == "Mini" then 5.7 elseif id == "Truck" then 9.6 elseif id == "Tank" then 9 else 8.3
end

-- Original five silhouettes, also used by the showroom.
function CarBody.buildLegacy(model, id, spec, root)
	local origin = if root then root.CFrame else CFrame.identity
	local width, length = spec.width, CarBody.legacyLength(id)
	local function detail(name, size, offset, color, rotation, material)
		local piece = Instance.new("Part")
		piece.Name = name
		piece.Size = size
		piece.CFrame = origin * CFrame.new(offset) * (rotation or CFrame.identity)
		piece.Color = color
		piece.Material = material or Enum.Material.SmoothPlastic
		piece.Anchored = root == nil
		piece.CanCollide = false
		piece.CanTouch = false
		piece.CanQuery = false
		if root then
			local weld = Instance.new("WeldConstraint")
			weld.Part0, weld.Part1, weld.Parent = root, piece, piece
			piece.Massless = true
		end
		piece.Parent = model
		return piece
	end
 local black=Color3.fromRGB(26,30,37);local glass=Color3.fromRGB(44,76,92);local metal=Color3.fromRGB(154,165,177);local paint=spec.color
 local function d(n,x,y,z,sx,sy,sz,col,rot,mat) return detail(n,Vector3.new(sx,sy,sz),Vector3.new(x,y,z),col,rot,mat) end
 d('Lower body',0,.06,0,width,.95,length,paint);d('Beltline',0,.57,0,width*.98,.36,length*.97,paint);d('Front hood',0,.83,-length*.28,width*.94,.4,length*.39,paint)
 local tall=id=='Truck' and 1.6 or id=='Tank' and 1.25 or id=='Sport' and .75 or 1.13
 local cabinZ=id=='Truck' and -.5 or .25;local cabinLen=length*(id=='Truck' and .32 or .39)
 d('Window cabin',0,.85+tall*.5,cabinZ,width*.75,tall,cabinLen,glass)
 d('Roof',0,.91+tall,cabinZ,width*.79,.19,cabinLen*.93,paint)
 for _,side in ipairs({-1,1}) do
  d('Side sill',side*width*.49,-.33,0,.16,.27,length*.86,black)
  d('A pillar',side*width*.36,.85+tall*.5,cabinZ-cabinLen*.47,.15,tall,.15,paint)
  d('B pillar',side*width*.38,.85+tall*.5,cabinZ,.13,tall,.13,paint)
  d('C pillar',side*width*.36,.85+tall*.5,cabinZ+cabinLen*.47,.18,tall,.18,paint)
  d('Mirror',side*width*.54,1,cabinZ-cabinLen*.33,.5,.23,.36,black)
  d('Handle',side*width*.506,.54,cabinZ+.25,.09,.12,.4,metal)
  for _,endZ in ipairs({-1,1}) do
   local wheel=d('Tire',side*width*.5,-.03,endZ*length*.32,.83,1.8,1.8,black);wheel.Shape=Enum.PartType.Cylinder
   local hub=d('Alloy rim',side*(width*.5+.43),-.03,endZ*length*.32,.12,1.08,1.08,metal);hub.Shape=Enum.PartType.Cylinder
   local cap=d('Hub cap',side*(width*.5+.5),-.03,endZ*length*.32,.1,.4,.4,black);cap.Shape=Enum.PartType.Cylinder
  end
  d('LED headlight',side*width*.33,.57,-length*.505,width*.25,.24,.14,Color3.fromRGB(255,244,204),nil,Enum.Material.Neon)
  d('Tail light',side*width*.33,.58,length*.505,width*.23,.25,.13,Color3.fromRGB(245,48,47),nil,Enum.Material.Neon)
 end
 d('Front bumper',0,-.22,-length*.505,width*.96,.34,.27,black);d('Rear bumper',0,-.22,length*.505,width*.96,.34,.27,black);d('Grille',0,.4,-length*.514,width*.32,.38,.15,black)
 if id=='Sport' then d('Spoiler',0,1.23,length*.4,width*.94,.13,.85,black);for _,side in ipairs({-1,1}) do d('Spoiler mount',side*width*.3,.96,length*.4,.16,.5,.3,black) end end
 if id=='Truck' then d('Bed liner',0,.83,length*.29,width*.74,.1,length*.35,black);for _,side in ipairs({-1,1}) do d('Bed rail',side*width*.43,1,length*.29,.3,.55,length*.38,paint) end end
 if id=='Tank' then d('Turret',0,2.4,0,width*.55,.5,2.7,paint);d('Barrel',0,2.4,-2,.5,.5,3,black) end
end

return CarBody
