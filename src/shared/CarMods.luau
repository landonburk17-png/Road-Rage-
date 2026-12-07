--[[ Car customization, shared by the server (the real car on the road) and the client (the try-on
	preview in the customize panel and the collection book). Options live in Config.Customize.Slots;
	which options a player owns and has on each car lives in CustomizeService.

	`mods` is always a table slot id -> option id (strings); a slot that is missing is stock.

	CarMods.apply(model, spec, mods, root) dresses a car that CarBody.build made: it repaints parts
	by their Role attribute (paint, accent, rim, chrome, glass, glow), adds or removes the underglow,
	and writes the horn on the model. It is idempotent and can run again on the same model whenever
	the mods change: the first time it touches a part it remembers the part's stock look in
	attributes, and "stock" puts that back. So it works the same on part-built bodies and on real
	mesh models (the loader marks the bodywork, and every part of a model whose entry has `roles`;
	other models' glass and rims are found by material and name), and a car that loses an option
	looks exactly as it did before.

	CarMods.tune(spec, mods) turns the tuning slots into the numbers CarRig drives with. The top
	speed bonus never takes a car past Config.Customize.SpeedCap, so tuning can't make a crate car
	faster than a game-pass car.

	Nothing here trusts a client: the server checks ownership before it ever calls apply with a
	player's mods, and an unknown slot or option is simply ignored. ]]
local CollectionService = game:GetService("CollectionService")

local Config = require(script.Parent.Config)
local CarBody = require(script.Parent.CarBody)
local Blueprints = require(script.Parent.CarBlueprints)

local CarMods = {}

local CFG = Config.Customize
CarMods.RAINBOW_TAG = "RoadRageRainbow" -- underglow that cycles colour (animated on each device)

-- Lookups built once: slot by id, option by slot and id, option index (for "tune" order).
local slotById, optionBy, indexOf = {}, {}, {}
for _, slot in CFG.Slots do
	slotById[slot.id] = slot
	optionBy[slot.id], indexOf[slot.id] = {}, {}
	for i, option in slot.options do
		optionBy[slot.id][option.id] = option
		indexOf[slot.id][option.id] = i
	end
end
CarMods.slotById = slotById

function CarMods.option(slotId, optionId)
	local options = optionBy[slotId]
	return if options and type(optionId) == "string" then options[optionId] else nil
end

-- Position of an option in its slot (1 = first). Tune levels are bought in this order.
function CarMods.index(slotId, optionId)
	local list = indexOf[slotId]
	return if list then list[optionId] else nil
end

-- Only the valid entries of a mods table (drops unknown slots and options).
function CarMods.clean(mods)
	local out = {}
	if type(mods) == "table" then
		for slotId, optionId in mods do
			if CarMods.option(slotId, optionId) then out[slotId] = optionId end
		end
	end
	return out
end

-- The option worn in each slot kind (first slot of that kind wins; there is one of each today).
local function byKind(mods)
	local out = {}
	for slotId, optionId in mods do
		local slot, option = slotById[slotId], CarMods.option(slotId, optionId)
		if slot and option and out[slot.kind] == nil then out[slot.kind] = option end
	end
	return out
end

-- Mesh models without `roles` only mark paint and accent; their glass and rims are recognised here, from the part's stock
-- look (a tint changes its transparency later), and the answer is written as its Role so every
-- later pass takes the Role path.
local function meshRole(part)
	if part:GetAttribute("StockColor") ~= nil then return nil end -- seen before and not glass or a rim
	local role = nil
	if part.Material == Enum.Material.Glass or (part.Transparency > 0.15 and part.Transparency < 0.95) then
		role = "glass"
	else
		-- Whole words only: "Trim" and "PrimaryPanel" are not rims.
		local name = " " .. string.lower(part.Name):gsub("[^%a]", " ") .. " "
		if string.find(name, " rims? ") or string.find(name, " hubcaps? ") then role = "rim" end
	end
	if role then part:SetAttribute("Role", role) end
	return role
end

local function remember(part)
	if part:GetAttribute("StockColor") == nil then
		part:SetAttribute("StockColor", part.Color)
		part:SetAttribute("StockMaterial", part.Material.Name)
		part:SetAttribute("StockReflectance", part.Reflectance)
		part:SetAttribute("StockTransparency", part.Transparency)
	end
end

local function restore(part)
	local color = part:GetAttribute("StockColor")
	if typeof(color) ~= "Color3" then return end
	part.Color = color
	for _, child in part:GetChildren() do
		local stock = child:GetAttribute("StockColor")
		if child:IsA("PointLight") and typeof(stock) == "Color3" then child.Color = stock end
	end
	local material = part:GetAttribute("StockMaterial")
	local ok, enum = pcall(function()
		return (Enum.Material :: any)[material]
	end)
	if ok and enum then part.Material = enum end
	part.Reflectance = part:GetAttribute("StockReflectance") or part.Reflectance
	part.Transparency = part:GetAttribute("StockTransparency") or part.Transparency
end

-- The car's paint colour with the mods on (trim "Body Colour" follows it).
local function paintColor(spec, kinds)
	return if kinds.paint then kinds.paint.color else spec.color
end

local function setGlow(part, option)
	part.Color = option.color
	-- Its light throws the same colour on the road (the Legendary glow's light is restored with it).
	for _, child in part:GetChildren() do
		if child:IsA("PointLight") then
			if child:GetAttribute("StockColor") == nil then child:SetAttribute("StockColor", child.Color) end
			child.Color = option.color
		end
	end
	part.Material = Enum.Material.Neon
	if option.rainbow then
		CollectionService:AddTag(part, CarMods.RAINBOW_TAG)
	elseif CollectionService:HasTag(part, CarMods.RAINBOW_TAG) then
		CollectionService:RemoveTag(part, CarMods.RAINBOW_TAG)
	end
end

-- The neon plate under a car that has none of its own (only Epic and Legendary cars come with one).
local function addGlow(model, spec, root)
	local blueprint = Blueprints[spec.body]
	if not blueprint then return nil end
	local glow = Instance.new("Part")
	glow.Name = "ModGlow"
	glow.Size = Vector3.new(blueprint.glowWidth or blueprint.width * 0.78, 0.06, blueprint.glowLength or blueprint.length * 0.7)
	glow.CFrame = (if root then root.CFrame else CFrame.identity) * CFrame.new(0, CarBody.GROUND + 0.22, blueprint.glowZ or 0)
	glow.Material = Enum.Material.Neon
	glow.CanCollide, glow.CanTouch, glow.CanQuery, glow.CastShadow, glow.Massless = false, false, false, false, true
	glow.Anchored = root == nil
	if root then
		local weld = Instance.new("WeldConstraint")
		weld.Part0, weld.Part1, weld.Parent = root, glow, glow
		-- A little light on the road under the car: the underglow is a night clip.
		local light = Instance.new("PointLight")
		light.Range, light.Brightness, light.Shadows = 9, 1.2, false
		light.Parent = glow
	end
	glow.Parent = model
	return glow
end

--[[ Dresses `model` (built by CarBody.build for the catalog row `spec`) in `mods`. `root` is the
	host chassis on the road, nil in a ViewportFrame. ]]
function CarMods.apply(model, spec, mods, root)
	if not model or not spec then return end
	mods = CarMods.clean(mods)
	local kinds = byKind(mods)
	local finish = kinds.finish and CarBody.FINISHES[kinds.finish.finish]
	local body = paintColor(spec, kinds)
	local hasGlow = false
	for _, part in model:GetChildren() do
		if not part:IsA("BasePart") or part.Name == "ModGlow" then continue end
		local role = part:GetAttribute("Role")
		if role == nil then role = meshRole(part) end
		if role == nil then continue end
		-- Only the car's own plate (an Epic or Legendary car's "Underglow") counts: a lit grille or a neon
		-- strip is a glow part too and takes the colour, but a bought underglow still needs a plate.
		if role == "glow" and part.Name == "Underglow" then hasGlow = true end
		local option = if role == "paint" then (kinds.paint or kinds.finish)
			elseif role == "accent" then kinds.accent
			elseif role == "rim" then kinds.rim
			elseif role == "chrome" then kinds.trim
			elseif role == "glass" then kinds.tint
			elseif role == "glow" then kinds.glow
			else nil
		if option == nil and part:GetAttribute("StockColor") == nil then continue end -- never touched, still stock
		remember(part)
		restore(part)
		if role == "paint" then
			if kinds.paint then part.Color = kinds.paint.color end
			if finish then part.Material, part.Reflectance = finish[1], finish[2] end
		elseif role == "accent" and kinds.accent then
			part.Color = kinds.accent.color
		elseif (role == "rim" and kinds.rim) or (role == "chrome" and kinds.trim) then
			local o = if role == "rim" then kinds.rim else kinds.trim
			part.Color = if o.bodyColor then body else o.color
			part.Reflectance = o.reflectance or part.Reflectance
		elseif role == "glass" and kinds.tint then
			part.Color = kinds.tint.color
			part.Transparency = kinds.tint.transparency or part.Transparency
			part.Reflectance = kinds.tint.reflectance or part.Reflectance
		elseif role == "glow" then
			if kinds.glow then
				setGlow(part, kinds.glow)
			elseif CollectionService:HasTag(part, CarMods.RAINBOW_TAG) then
				CollectionService:RemoveTag(part, CarMods.RAINBOW_TAG)
			end
		end
	end
	-- Underglow on a car that has none of its own.
	local extra = model:FindFirstChild("ModGlow")
	if kinds.glow and not hasGlow then
		extra = extra or addGlow(model, spec, root)
		if extra then setGlow(extra, kinds.glow) end
	elseif extra then
		extra:Destroy()
	end
	model:SetAttribute("Horn", if mods.horn then mods.horn else nil)
	model:SetAttribute("Custom", next(mods) ~= nil)
end

-- What the honk bubble says for a car model: (text, colour, pitch), or nil for the stock honk.
function CarMods.horn(model)
	local id = model and model:GetAttribute("Horn")
	local option = CarMods.option("horn", id)
	if option then
		return option.text, option.color, option.pitch
	end
	return nil
end

--[[ The tuning numbers for a car: { speed = studs/s added to top speed, accel = gain multiplier,
	grip = sideways grip multiplier }. The speed bonus stops at SpeedCap, and a car already at or
	over the cap (the game-pass cars) gets none. ]]
function CarMods.tune(spec, mods)
	mods = CarMods.clean(mods)
	local speed, accel, grip = 0, 1, 1
	for slotId, optionId in mods do
		local slot, option = slotById[slotId], CarMods.option(slotId, optionId)
		if slot and slot.kind == "tune" and option then
			speed += option.speed or 0
			accel *= option.accel or 1
			grip *= option.grip or 1
		end
	end
	local base = (spec and spec.speed) or 0
	speed = math.clamp(math.min(speed, CFG.SpeedCap - base), 0, 50)
	return { speed = speed, accel = accel, grip = grip }
end

-- Sum of tune levels on a car (0 to 9 today): shown on its plate as "⚙ N".
function CarMods.tuneLevel(mods)
	local total = 0
	for slotId, optionId in CarMods.clean(mods) do
		local slot = slotById[slotId]
		if slot and slot.kind == "tune" then total += CarMods.index(slotId, optionId) or 0 end
	end
	return total
end

return CarMods
