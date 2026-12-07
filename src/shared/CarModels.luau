--!strict
--[[ Real (mesh) car models for the collection: which model dresses which car.

	A car in CarCatalog always has a part-built body (CarBlueprints). When a model is listed here for
	its body style, or for the car itself, the server prepares that model once at start-up
	(Services/CarModelLoader) and CarBody.build uses it instead; if the model can't be loaded or
	doesn't pass the checks, the car quietly keeps its part-built body. So a missing or broken model
	never breaks a car, and a body can be upgraded without touching CarCatalog.

	Where a model comes from:
	  asset = <id>   loaded at run time with InsertService:LoadAsset. Roblox only allows that for
	                 models made by Roblox or owned by the game's owner (checked in Studio 2026-12-03:
	                 someone else's free Creator Store model fails with "not authorized"). So ids here
	                 are Roblox-made vehicles, or models the owner has published or taken themselves.
	  (no asset)     a model placed by hand in ServerStorage.<Sources>, named like the key here (a body
	                 style or a car id). That is how a Creator Store model by another creator gets in:
	                 insert it in Studio, drag it into the folder, save the place. A model in that
	                 folder with no entry here is used too, with the defaults. A model placed there
	                 under a key whose entry has an asset replaces the asset and starts from the
	                 defaults too (that entry was written for the asset's parts), or from the entry's
	                 `placed` table when it has one.
	                 A model whose parts follow the artist brief's names (a part "Body" and wheels
	                 "Tire_..." / "Rim_...") gets `roles = BRIEF` by itself, so Claude's meshes and any
	                 brief-made model need no entry here at all.

	Either way the loader copies only the visible parts and their textures. Scripts, seats, sounds,
	constraints and GUIs in the source are never copied and never run.

	Entry fields, all optional:
	  asset    number   see above
	  yaw      number   degrees to turn the model so its nose points to -Z, when the loader's guess
	                    (the VehicleSeat's direction, else the model's own front) is wrong
	  fit      number   length in studs to scale the model to (default: sized to the footprint of the
	                    body's blueprint, which is the car's collision box)
	  lift     number   studs to raise (+) or lower (-) the model after its wheels are put on the road
	  paint    { string }  names (Lua patterns, lower case) of the parts that take the car's colour.
	                    Without it the loader looks for parts named like bodywork ("body", "paint"...)
	                    and, failing that, takes the model's largest coloured shell.
	  accent   { string }  names of the parts that take the car's accent colour
	  pick     string   when the source holds several cars (colour variants side by side), the name
	                    (pattern, lower case) of the one to use; default the first
	  drop     { string }  names of parts or folders to leave out (a taxi sign, a spoiler)
	  keepColors boolean   true keeps the model's own colours (for a model that is one textured mesh)
	  placed   Entry    for an entry with an asset: the fields to use instead when a model placed by hand
	                    in ServerStorage.<Sources> replaces that asset (`placed = { yaw = 180 }`)
	  roles    { { pattern, role } }  part names (Lua patterns, lower case; a part's folder or model
	                    name counts too) and the blueprint role each gives: "paint", "accent", "glass",
	                    "rim", "tire", "dark", "chrome", "white", "seat", "red", "cone", "light", "tail",
	                    "amber", "glow". The first match wins. "glow" is neon in the car's accent (or
	                    paint, when the accent is dark), like a part-built body's, and takes the underglow
	                    colour in the paint shop.
	                    Glass, tyres, trim and lamps then look like a part-built car's (CarBody.styleRole)
	                    and CarMods can tint and recolour them. BRIEF below is the naming every model
	                    made from our artist brief follows (Body..., Accent_..., Glass, Rim_..., Tire_...,
	                    Headlight, BrakeLight, Trim_...). A hand-placed model named that way gets it by
	                    itself; one loaded by asset id needs `roles = BRIEF` in its entry.

	Props: a part with "_Prop_" in its name (the brief's way of marking what makes the collection's car
	special: the taxi's roof sign, racing stripes) is left off NPC traffic cars, which wear these models
	too (CarBody.build's `props = false`), so the traffic stays plain sedans and coupes. ]]

export type Entry = {
	asset: number?,
	yaw: number?,
	fit: number?,
	lift: number?,
	paint: { string }?,
	accent: { string }?,
	pick: string?,
	drop: { string }?,
	keepColors: boolean?,
	roles: { { string } }?,
	placed: Entry?,
}

-- The part names of the artist brief (the "Car model artist brief" doc, 2026-12-07), as roles.
-- Anchored at the start of the name, so "Trim_Body" is trim, not bodywork.
local BRIEF: { { string } } = {
	{ "^body", "paint" },
	{ "^accent", "accent" },
	{ "^glass", "glass" },
	{ "^window", "glass" },
	{ "^rim", "rim" },
	{ "^tire", "tire" },
	{ "^tyre", "tire" },
	{ "^headlight", "light" },
	{ "^brakelight", "tail" },
	{ "^taillight", "tail" },
	{ "^blinker", "amber" },
	{ "^glow", "glow" },
	{ "^white", "white" },
	{ "^seat", "seat" },
	{ "^red_", "red" }, -- fixed red (the ice cream's cherry, a stop sign); the underscore keeps "Redline" out
	{ "^tan_", "cone" }, -- fixed tan (a wafer cone, wooden crates); the underscore keeps "Tank" and "Tandem" out
	{ "^chrome", "chrome" },
	{ "^tailpipe", "chrome" },
	{ "^trim", "dark" },
	{ "^interior", "dark" },
}

-- Roblox's own drivable vehicles (Creator Store, creator "Roblox", published 2021): mesh bodies of 25
-- to 50 visible parts with plain-coloured panels, so they repaint cleanly. Each asset holds several
-- colour variants and a visible suspension rig under the floor, which is left out.
-- Part names were read from the assets in Studio on 2026-12-03.
local RIG = { "^floorpanel$", "^redressmount$", "^torsionbar", "^steeringrack", "^steeringknucklearm$", "^arm$", "^strutmount$" }

-- True for a prop part (see the header): "Glow_Prop_TaxiSign", "Accent_Prop_Stripes".
local function isProp(name: string): boolean
	local lower = string.lower(name)
	return string.find(lower, "_prop_", 1, true) ~= nil or string.sub(lower, -5) == "_prop"
end

local CarModels = {
	-- ReplicatedStorage folder the prepared models are put in (made by the server, not saved).
	Folder = "RoadRageCarModels",
	-- ServerStorage folder for models inserted by hand in Studio.
	Sources = "RoadRageCarModelSources",
	-- Decal / texture images inside source models that Roblox refuses to serve ("Asset is not
	-- approved for the requester"). They are left off the copy: each one printed an error per car.
	-- 2919629328: the "rear1-1" badge decal on the Pickup Truck's rear fender (seen 2026-12-06).
	BlockedImages = { 2919629328 } :: { number },
	-- By body style (CarCatalog `body`): every car on that body gets the model, in its own colours.
	Bodies = {
		Coupe = { asset = 6433323089, pick = "red", drop = RIG, paint = { "^body$", "^bumper$", "^left_door$", "^right_door$" } }, -- Sports Car
		Super = { asset = 6433330180, pick = "blue", drop = RIG, paint = { "^l_door$", "^r_door$", "^bumper$", "^fenders$", "^hood_scoop$", "^roof$", "^trunk$" }, accent = { "_wheel_trim$" } }, -- Supercar
		Taxi = { asset = 6418239833, pick = "orange", drop = RIG, paint = { "_door$", "_fender$", "_bumper$", "^hood$", "^roof$" } }, -- Sedan
		Wagon = { asset = 6418234850, pick = "blue", drop = RIG, paint = { "_door$", "^bumper$", "^fenders$", "^hood$", "^roof$", "^trunk$" } }, -- SUV
		Offroad = { asset = 6418221666, pick = "pink", drop = RIG, paint = { "_door$", "_fender$", "^rear_fender$", "^hood$" } }, -- Light Utility Vehicle
		Pickup = { asset = 6418225759, pick = "white", drop = RIG, paint = { "_door$", "_door_mirror_frame$", "_fender$", "^body$", "^roof$" }, accent = { "^trim_red$" } }, -- Pickup Truck
		Van = { asset = 6433316269, pick = "white", drop = RIG, paint = { "^l_door$", "^r_door$", "^roof_hood$", "^sides$" } }, -- Van
		Buggy = { asset = 6433272094, drop = RIG, paint = { "^fender_front$", "^fender_rear$" } }, -- Dune Buggy
		-- Claude's own meshes (tools/car-mesh, FBX files in the project files' car-models folder) need no
		-- line here: imported into ServerStorage.<Sources> under their body's name, they are found and
		-- read with BRIEF by themselves. A model placed there under a body that has an asset above (Super,
		-- Taxi, Coupe, Pickup...) replaces that asset. The exceptions need a line: a body with no wheels,
		-- which can't be recognised by its tyres, and one whose size the footprint rule would get wrong.
		Hover = { roles = BRIEF, lift = 0.3 }, -- Claude's mesh: floats 0.3 studs over the road on its glowing pads
		Monster = { roles = BRIEF, fit = 9.4 }, -- Claude's mesh: its tyres stand far outside the body, so it is sized by length (body 8.8 like the blueprint, tube bumpers past it)
	} :: { [string]: Entry },
	-- By car id: wins over the body's model (a one-off for a Legendary or a game-pass car).
	-- Day One set: the Roblox-made vehicles the game wore before Claude's meshes, each on its own car so
	-- it stays in the game after the body's mesh replaces it. Same settings as the Bodies lines above.
	Cars = {
		DailyDriver = { asset = 6418239833, pick = "orange", drop = RIG, paint = { "_door$", "_fender$", "_bumper$", "^hood$", "^roof$" } }, -- Sedan
		Carpool = { asset = 6433316269, pick = "white", drop = RIG, paint = { "^l_door$", "^r_door$", "^roof_hood$", "^sides$" } }, -- Van
		SchoolRun = { asset = 6418234850, pick = "blue", drop = RIG, paint = { "_door$", "^bumper$", "^fenders$", "^hood$", "^roof$", "^trunk$" } }, -- SUV
		Scout = { asset = 6418221666, pick = "pink", drop = RIG, paint = { "_door$", "_fender$", "^rear_fender$", "^hood$" } }, -- Light Utility Vehicle
		Workhorse = { asset = 6418225759, pick = "white", drop = RIG, paint = { "_door$", "_door_mirror_frame$", "_fender$", "^body$", "^roof$" }, accent = { "^trim_red$" } }, -- Pickup Truck
		DuneHopper = { asset = 6433272094, drop = RIG, paint = { "^fender_front$", "^fender_rear$" } }, -- Dune Buggy
		RedMist = { asset = 6433323089, pick = "red", drop = RIG, paint = { "^body$", "^bumper$", "^left_door$", "^right_door$" } }, -- Sports Car
		BlueStreak = { asset = 6433330180, pick = "blue", drop = RIG, paint = { "^l_door$", "^r_door$", "^bumper$", "^fenders$", "^hood_scoop$", "^roof$", "^trunk$" }, accent = { "_wheel_trim$" } }, -- Supercar
	} :: { [string]: Entry },
	-- The artist brief's part names as `roles` (see above), for entries written elsewhere.
	BriefRoles = BRIEF,
	isProp = isProp,
}

return CarModels
