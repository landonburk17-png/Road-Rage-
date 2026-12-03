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
	                 folder with no entry here is used too, with the defaults.

	Either way the loader copies only the visible parts and their textures. Scripts, seats, sounds,
	constraints and GUIs in the source are never copied and never run.

	Entry fields, all optional:
	  asset    number   see above
	  yaw      number   degrees to turn the model so its nose points to -Z, when the loader's guess
	                    (the VehicleSeat's direction, else the model's own front) is wrong
	  fit      number   length in studs to scale the model to (default: the body's blueprint length,
	                    which is also the size of the car's collision box)
	  lift     number   studs to raise (+) or lower (-) the model after its wheels are put on the road
	  paint    { string }  names (Lua patterns, lower case) of the parts that take the car's colour.
	                    Without it the loader looks for parts named like bodywork ("body", "paint"...)
	                    and, failing that, takes the model's largest coloured shell.
	  accent   { string }  names of the parts that take the car's accent colour
	  drop     { string }  names of parts or folders to leave out (a taxi sign, a spoiler)
	  keepColors boolean   true keeps the model's own colours (for a model that is one textured mesh) ]]

export type Entry = {
	asset: number?,
	yaw: number?,
	fit: number?,
	lift: number?,
	paint: { string }?,
	accent: { string }?,
	drop: { string }?,
	keepColors: boolean?,
}

local CarModels = {
	-- ReplicatedStorage folder the prepared models are put in (made by the server, not saved).
	Folder = "RoadRageCarModels",
	-- ServerStorage folder for models inserted by hand in Studio.
	Sources = "RoadRageCarModelSources",
	-- By body style (CarCatalog `body`): every car on that body gets the model, in its own colours.
	Bodies = {} :: { [string]: Entry },
	-- By car id: wins over the body's model (a one-off for a Legendary or a game-pass car).
	Cars = {} :: { [string]: Entry },
}

return CarModels
