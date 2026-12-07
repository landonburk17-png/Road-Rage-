--[[ Real (mesh) car models: turns a source model into a clean body template once, at server start.

	Sources are listed in ReplicatedStorage.RoadRage.CarModels: an asset id loaded with
	InsertService:LoadAsset, or a model placed by hand in ServerStorage.<CarModels.Sources>. A source is
	whatever its author shipped: a drivable car full of scripts, seats, sounds, constraints and GUIs,
	any size, facing any way. A template is only what CarBody needs:

	  * copies of the visible parts with their textures, and nothing else. The source itself is never
	    parented into the game and none of its scripts is copied, so nothing in it can run;
	  * turned so the nose points to -Z, scaled to the car's collision box, wheels on the road, centred
	    on the chassis (the same frame the part-built blueprints use);
	  * the bodywork marked (attribute Role = "paint" / "accent") so each car keeps its own colours,
	    and, when the entry has `roles`, every named part marked and styled (glass, tyres, trim, lamps).
	    A hand-placed model named the artist brief's way gets `roles` without an entry (briefNamed).

	Templates go to ReplicatedStorage.<CarModels.Folder>, named by body style or car id, where the
	server (cars on the road) and the clients (the collection book's thumbnails) clone them through
	CarBody.build. A source that can't be loaded, or is too heavy, is skipped with a warning and the
	car keeps its part-built body.

	GarageService starts this before the add-on boots, so it must not require road or traffic services. ]]
local InsertService = game:GetService("InsertService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Blueprints = require(Shared:WaitForChild("CarBlueprints"))
local CarBody = require(Shared:WaitForChild("CarBody"))
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))
local CarModels = require(Shared:WaitForChild("CarModels"))
local Config = require(Shared:WaitForChild("Config"))

local MC = Config.Collection.Models

local Loader = {}

local started = false
local pending = 0

-- What may ride along on a copied part. Everything else a source part holds is left behind.
local APPEARANCE = { SurfaceAppearance = true, Decal = true, Texture = true, SpecialMesh = true, BlockMesh = true, CylinderMesh = true }
-- Part names that usually mean painted bodywork, tried when an entry names no paint parts.
local PAINT_NAMES = { "paint", "body", "shell", "carbody", "exterior" }

local function matches(name: string, patterns): boolean
	if not patterns then
		return false
	end
	local lower = string.lower(name)
	for _, pattern in patterns do
		if string.find(lower, pattern) then
			return true
		end
	end
	return false
end

-- True when `instance`, or a folder / model it sits in below `top`, is named in `patterns`.
local function named(instance: Instance, top: Instance, patterns): boolean
	local node: Instance? = instance
	while node and node ~= top do
		if matches(node.Name, patterns) then
			return true
		end
		node = node.Parent
	end
	return false
end

-- The role an entry's `roles` list gives `instance` by its name, or by the name of a folder or model
-- that wraps only it (an importer may wrap each mesh in a model named after it). A group holding
-- several parts never names them: Roblox's vehicles keep wheels and trim inside a model called "Body".
local function roleFor(instance: Instance, top: Instance, roles): string?
	local node: Instance? = instance
	while node and node ~= top do
		if node ~= instance and #node:GetChildren() > 1 then
			return nil
		end
		local lower = string.lower(node.Name)
		for _, pair in roles do
			if string.find(lower, pair[1]) then
				return pair[2]
			end
		end
		node = node.Parent
	end
	return nil
end

-- True for a model named the artist brief's way: a part called "Body" and wheels called "Tire_..." or
-- "Rim_..." and no seats (Claude's meshes from tools/car-mesh, or an artist's). Such a model needs no
-- CarModels entry: the loader reads its parts with CarModels.BriefRoles.
local function briefNamed(source: Instance): boolean
	local body, wheel = false, false
	for _, item in source:GetDescendants() do
		if item:IsA("Seat") or item:IsA("VehicleSeat") then
			return false -- a drivable store car (its "Body" and "Rim_" parts were never named for us)
		elseif item:IsA("BasePart") then
			local lower = string.lower(item.Name)
			if lower == "body" then
				body = true
			elseif string.find(lower, "^tire_") or string.find(lower, "^tyre_") or string.find(lower, "^rim_") then
				wheel = true
			end
		end
	end
	return body and wheel
end

-- Half the size of a turned box along the three axes of the frame `cf` is expressed in.
local function reach(cf: CFrame, size: Vector3): Vector3
	local x, y, z = size.X / 2, size.Y / 2, size.Z / 2
	local r, u, l = cf.RightVector, cf.UpVector, cf.LookVector
	return Vector3.new(
		math.abs(r.X) * x + math.abs(u.X) * y + math.abs(l.X) * z,
		math.abs(r.Y) * x + math.abs(u.Y) * y + math.abs(l.Y) * z,
		math.abs(r.Z) * x + math.abs(u.Z) * y + math.abs(l.Z) * z
	)
end

-- Which way the source's nose points, as a rotation about the vertical. A drivable car has a
-- VehicleSeat, whose front is the car's front; otherwise the model's own pivot has to do, and the
-- entry's `yaw` corrects a wrong guess.
local function heading(source: Instance, entry): CFrame
	local seat = source:FindFirstChildWhichIsA("VehicleSeat", true)
	local frame = if seat then seat.CFrame elseif source:IsA("PVInstance") then source:GetPivot() else CFrame.identity
	local look = frame.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude < 0.1 then
		flat = Vector3.new(0, 0, -1)
	end
	return CFrame.lookAt(Vector3.zero, flat.Unit) * CFrame.Angles(0, math.rad(entry.yaw or 0), 0)
end

-- One asset often holds several cars side by side (Roblox's own vehicles ship three to five colour
-- variants in one model). A car is the largest branch of the source that holds exactly one
-- VehicleSeat; `pick` chooses one by name, otherwise the first is taken. A source with one seat or
-- none is used whole.
local function chooseCar(source: Instance, entry): Instance
	local seats = {}
	for _, item in source:GetDescendants() do
		if item:IsA("VehicleSeat") then
			table.insert(seats, item)
		end
	end
	if #seats < 2 then
		return source
	end
	local function seatsIn(branch: Instance): number
		local count = 0
		for _, seat in seats do
			if seat:IsDescendantOf(branch) then
				count += 1
			end
		end
		return count
	end
	local cars = {}
	for _, seat in seats do
		local branch: Instance = seat
		while branch.Parent and branch.Parent ~= source and seatsIn(branch.Parent) == 1 do
			branch = branch.Parent
		end
		if branch.Parent and seatsIn(branch.Parent) == 1 then
			branch = branch.Parent -- (only when the parent is the source itself and holds one car)
		end
		if not table.find(cars, branch) then
			table.insert(cars, branch)
		end
	end
	for _, car in cars do
		if car:IsA("VehicleSeat") then
			return source -- seats that share a parent are one car with several seats: use it whole
		end
	end
	if entry.pick then
		for _, car in cars do
			if matches(car.Name, { entry.pick }) then
				return car
			end
		end
	end
	return cars[1]
end

local function showsUp(part: BasePart): boolean
	if part:IsA("Terrain") or part:IsA("Seat") or part:IsA("VehicleSeat") or part:IsA("SpawnLocation") then
		return false
	end
	if part.Transparency >= 0.95 then
		return false -- collision hulls, sensors, the hidden root
	end
	return math.max(part.Size.X, part.Size.Y, part.Size.Z) <= MC.MaxPartSize -- no stray baseplates or display stands
end

-- True for a decal or texture image listed in CarModels.BlockedImages (asset ids that fail to load).
local function blockedImage(content: string): boolean
	for _, id in CarModels.BlockedImages or {} do
		if string.find(content, tostring(id), 1, true) then
			return true
		end
	end
	return false
end

-- A copy of one part with only its looks. The copy is never parented before this strips it.
local function copyOf(part: BasePart): BasePart?
	local wasArchivable = part.Archivable
	part.Archivable = true
	local copy = part:Clone()
	part.Archivable = wasArchivable
	if not copy then
		return nil
	end
	for _, child in copy:GetChildren() do
		if (child:IsA("Decal") or child:IsA("Texture")) and blockedImage(child.Texture) then
			child:Destroy() -- an image Roblox won't serve to this game: it only fills the output with errors
		elseif APPEARANCE[child.ClassName] then
			child:ClearAllChildren()
		else
			child:Destroy()
		end
	end
	copy.Anchored = true
	copy.CanCollide, copy.CanTouch, copy.CanQuery = false, false, false
	copy.Massless = true
	copy:SetAttribute("Role", nil) -- ours to set: CarBody paints by it
	for _, tag in copy:GetTags() do
		copy:RemoveTag(tag) -- a tag could switch on some other script's behaviour for this part
	end
	return copy
end

local function saturation(color: Color3): number
	local _, s = color:ToHSV()
	return s
end

-- Marks the bodywork. With no names to go by: the colour that covers the most of the car, leaning
-- toward a real colour over grey (a blue car's panels beat its black tyres and grey underside).
local function markPaint(parts: { { source: BasePart, copy: BasePart } }, entry)
	if entry.keepColors then
		return
	end
	local found = false
	for _, pair in parts do
		if pair.copy:GetAttribute("Role") == "paint" then
			found = true -- already marked by the entry's `roles`
		end
	end
	for _, pair in parts do
		-- By the part's own name: Roblox's vehicles keep every panel in a model called "Body".
		if entry.accent and matches(pair.source.Name, entry.accent) then
			pair.copy:SetAttribute("Role", "accent")
		elseif entry.paint and matches(pair.source.Name, entry.paint) then
			pair.copy:SetAttribute("Role", "paint")
			found = true
		end
	end
	if found then
		return
	end
	if entry.paint then
		-- Listed names that match nothing (a model placed by hand under a body whose list was written
		-- for another model) fall back to the guess instead of leaving the car in its stock colours.
		warn("[RoadRage] Car model: no part matched its paint names, guessing the bodywork")
	end
	local function paintable(copy: BasePart): boolean
		-- A texture replaces the part's colour, glass and lamps keep theirs.
		if copy.Transparency > 0.15 or copy.Material == Enum.Material.Glass or copy.Material == Enum.Material.Neon then
			return false
		end
		if copy:IsA("MeshPart") and copy.TextureID ~= "" then
			return false
		end
		return copy:FindFirstChildWhichIsA("SurfaceAppearance") == nil
	end
	local groups, total = {}, 0
	for _, pair in parts do
		local copy = pair.copy
		local size = copy.Size
		local area = size.X * size.Y + size.Y * size.Z + size.X * size.Z
		total += area
		if paintable(copy) and not copy:GetAttribute("Role") then
			local color = copy.Color
			local key = string.format("%d,%d,%d", math.floor(color.R * 16 + 0.5), math.floor(color.G * 16 + 0.5), math.floor(color.B * 16 + 0.5))
			local group = groups[key]
			if not group then
				group = { area = 0, list = {}, named = 0, color = color }
				groups[key] = group
			end
			group.area += area
			table.insert(group.list, copy)
			if matches(pair.source.Name, PAINT_NAMES) then
				group.named += area
			end
		end
	end
	local best, bestScore = nil, 0
	for _, group in groups do
		local _, _, value = group.color:ToHSV()
		-- Tyres and trim are near black: they only win when nothing else is there.
		local score = (group.area + 2 * group.named) * (0.35 + saturation(group.color)) * (if value < 0.15 then 0.2 else 1)
		if score > bestScore then
			best, bestScore = group, score
		end
	end
	if best and best.area >= total * MC.MinPaintShare then
		for _, copy in best.list do
			copy:SetAttribute("Role", "paint")
		end
	end
end

-- Builds the template for `key` from `source` (the loaded asset or the hand-placed model), or returns
-- nil and the reason.
local function prepare(key: string, whole: Instance, entry, fitLength: number, fitWidth: number): (Model?, string?)
	local source = chooseCar(whole, entry)
	local turn = heading(source, entry)
	local back = turn:Inverse()
	local parts = {}
	if source:IsA("BasePart") and showsUp(source) then
		table.insert(parts, source) -- a car that is one textured mesh arrives as a bare MeshPart
	end
	for _, item in source:GetDescendants() do
		if item:IsA("BasePart") and showsUp(item) and not (entry.drop and named(item, source, entry.drop)) then
			table.insert(parts, item)
		end
	end
	if #parts == 0 then
		return nil, "it has no visible parts"
	elseif #parts > MC.MaxParts then
		return nil, string.format("it has %d visible parts (the limit is %d, Config.Collection.Models.MaxParts)", #parts, MC.MaxParts)
	end
	-- The car's box in its own frame (nose to -Z). `plainTop` leaves the props out (CarModels.isProp):
	-- NPC traffic wears the model without them, so its roof is lower than a taxi sign.
	local low = Vector3.new(math.huge, math.huge, math.huge)
	local high = -low
	local plainTop = -math.huge
	for _, part in parts do
		local cf = back * part.CFrame
		local half = reach(cf, part.Size)
		low = low:Min(cf.Position - half)
		high = high:Max(cf.Position + half)
		if not CarModels.isProp(part.Name) then
			plainTop = math.max(plainTop, cf.Position.Y + half.Y)
		end
	end
	local size = high - low
	if size.X < 0.5 or size.Z < 0.5 then
		return nil, "it is too small to be a car"
	end
	-- One scale for all three axes. The game's cars are short and wide next to a real car's shape, so
	-- a model can't match the collision box both ways: it gets the same footprint area (a little
	-- longer and a little narrower than the box), within the two slacks.
	local scale = math.sqrt((fitLength * fitWidth) / (size.Z * size.X))
	scale = math.min(scale, fitLength * MC.LengthSlack / size.Z, fitWidth * MC.WidthSlack / size.X)
	if entry.fit then
		scale = entry.fit / size.Z
	end
	local centre = Vector3.new((low.X + high.X) / 2, low.Y, (low.Z + high.Z) / 2)
	local lift = CarBody.GROUND + (entry.lift or 0)

	local template = Instance.new("Model")
	template.Name = key
	local pairsMade = {}
	for _, part in parts do
		local copy = copyOf(part)
		if copy then
			local cf = back * part.CFrame
			local offset = (cf.Position - centre) * scale + Vector3.new(0, lift, 0)
			copy.Size = part.Size * scale
			copy.CFrame = CFrame.new(offset) * cf.Rotation
			for _, child in copy:GetChildren() do
				if child:IsA("DataModelMesh") then
					child.Offset *= scale -- in studs, so it shrinks with the car
					if child:IsA("SpecialMesh") and child.MeshType == Enum.MeshType.FileMesh then
						child.Scale *= scale -- a file mesh has its own size, apart from the part's
					end
				elseif child:IsA("Texture") then
					child.StudsPerTileU *= scale
					child.StudsPerTileV *= scale
					child.OffsetStudsU *= scale
					child.OffsetStudsV *= scale
				end
			end
			copy.CastShadow = math.max(copy.Size.X, copy.Size.Y, copy.Size.Z) > MC.ShadowMinSize
			copy.Parent = template
			table.insert(pairsMade, { source = part, copy = copy })
		end
	end
	if entry.roles and not entry.keepColors then
		-- Parts named by role (the artist brief's names): glass, tyres, trim and lamps get the look of a
		-- part-built car's, bodywork and accents are marked for each car's own colours. An imported
		-- mesh arrives as plain plastic in whatever colours its file had, so nothing is fixed by hand.
		for _, pair in pairsMade do
			local role = roleFor(pair.source, source, entry.roles)
			if role then
				CarBody.styleRole(pair.copy, role)
			end
		end
	end
	markPaint(pairsMade, entry)
	for _, pair in pairsMade do
		-- A union shows its own colours until told to use the part's.
		if pair.copy:IsA("PartOperation") and pair.copy:GetAttribute("Role") then
			pair.copy.UsePartColor = true
		end
	end
	template:SetAttribute("Length", size.Z * scale)
	template:SetAttribute("Width", size.X * scale)
	template:SetAttribute("Height", size.Y * scale + lift) -- the roof, over the chassis centre
	template:SetAttribute("PlainHeight", (math.max(plainTop, low.Y) - low.Y) * scale + lift) -- the same without props
	template:SetAttribute("Parts", #pairsMade)
	return template, nil
end

-- The asset as Roblox hands it over: a container that is never put into the game.
local function fetch(assetId: number): Instance?
	for attempt = 1, 3 do
		local ok, result = pcall(function()
			return InsertService:LoadAsset(assetId)
		end)
		if ok and result then
			return result
		end
		if attempt == 3 then
			warn(string.format("[RoadRage] Car model %d could not be loaded (%s). Roblox only loads models made by Roblox or owned by the game's owner.", assetId, tostring(result)))
		else
			task.wait(attempt)
		end
	end
	return nil
end

-- The collision box a key's model has to fit: the body's blueprint, or the car's.
local function boxFor(key: string): (number, number)
	local car = CarCatalog.byId[key]
	local blueprint = Blueprints[if car then car.body else key]
	if blueprint then
		return blueprint.length, blueprint.width
	end
	return MC.DefaultLength, MC.DefaultWidth
end

function Loader.start()
	if started then
		return
	end
	started = true
	local folder = Instance.new("Folder")
	folder.Name = CarModels.Folder
	folder.Parent = ReplicatedStorage
	if not (Config.Collection.Enabled and MC.Enabled) then
		return
	end
	local jobs = {} -- [key] = { entry, source? }
	for body, entry in CarModels.Bodies do
		jobs[body] = { entry = entry }
	end
	for carId, entry in CarModels.Cars do
		jobs[carId] = { entry = entry }
	end
	local placed = ServerStorage:FindFirstChild(CarModels.Sources)
	if placed then
		for _, child in placed:GetChildren() do
			local job = jobs[child.Name]
			if not job then
				job = { entry = {} }
				jobs[child.Name] = job
			end
			if job.source then
				warn(string.format("[RoadRage] Two car models are named '%s' in ServerStorage.%s: one is used, remove the other", child.Name, CarModels.Sources))
				continue
			end
			job.source = child -- a model saved in the place wins over an asset id
			if job.entry.asset then
				-- Everything in an asset's entry (pick, drop, paint and accent names...) was written for
				-- that asset's parts, not for this model: it starts from the entry's `placed` corrections.
				job.entry = table.clone(job.entry.placed or {})
			end
			if not job.entry.roles and not job.entry.keepColors and briefNamed(child) then
				local own = table.clone(job.entry) -- never change the shared CarModels table
				own.roles = CarModels.BriefRoles
				job.entry = own
			end
		end
	end
	for key, job in jobs do
		if not (CarCatalog.byId[key] or Blueprints[key]) then
			warn("[RoadRage] Car model '" .. key .. "' matches no body style or car id, so nothing uses it")
			continue
		end
		pending += 1
		task.spawn(function()
			local ok, problem = pcall(function()
				local entry = job.entry
				local source = job.source
				local loaded = nil
				if not source and entry.asset then
					loaded = fetch(entry.asset)
					source = loaded
				end
				if not source then
					return
				end
				local length, width = boxFor(key)
				local template, reason = prepare(key, source, entry, length, width)
				if loaded then
					loaded:Destroy()
				end
				if template then
					template.Parent = folder
				else
					warn(string.format("[RoadRage] Car model '%s' is not used: %s. The car keeps its part-built body.", key, tostring(reason)))
				end
			end)
			if not ok then
				warn("[RoadRage] Car model '" .. key .. "' failed: " .. tostring(problem))
			end
			pending -= 1
		end)
	end
end

-- Waits until every model is ready, at most `seconds`. A car spawned before that keeps its
-- part-built body until it respawns, so the first join of a new server waits a moment here.
function Loader.wait(seconds: number)
	local deadline = os.clock() + seconds
	while pending > 0 and os.clock() < deadline do
		task.wait(0.1)
	end
end

return Loader
