--!strict
--[[ New garage cars, in showroom order. Minutes and passId are alternative unlocks.
	Set minutes to nil for a pass-only car. A nil passId disables its purchase button.
	Use permanent IDs for cars so players keep their collection when labels or tuning change. ]]

export type Spec = {
	id: string, label: string, body: string, speed: number, hp: number,
	width: number, length: number, color: Color3, accent: Color3,
	minutes: number?, passId: number?,
}

local rgb = Color3.fromRGB
local cars: {Spec} = {
	{ id = "SandFlea", label = "Sand Flea", body = "Buggy", speed = 82, hp = 70,
		width = 4.5, length = 6.4, color = rgb(255, 155, 36), accent = rgb(45, 214, 203), minutes = 3 },
	{ id = "NightCab", label = "Night Cab", body = "Taxi", speed = 76, hp = 115,
		width = 5, length = 8.7, color = rgb(255, 198, 33), accent = rgb(32, 34, 45), minutes = 10 },
	{ id = "ParcelVan", label = "Parcel Rocket", body = "Van", speed = 68, hp = 150,
		width = 5.5, length = 9, color = rgb(67, 75, 194), accent = rgb(255, 165, 72), minutes = 20 },
	{ id = "Coastliner", label = "Coastliner", body = "Wagon", speed = 79, hp = 120,
		width = 5.1, length = 9.4, color = rgb(52, 195, 180), accent = rgb(255, 224, 172), minutes = 30 },
	{ id = "Trailbreaker", label = "Trailbreaker", body = "Offroad", speed = 72, hp = 200,
		width = 5.8, length = 8.2, color = rgb(210, 79, 48), accent = rgb(251, 209, 104), minutes = 45 },
	{ id = "Slipstream", label = "Slipstream GT", body = "Coupe", speed = 103, hp = 85,
		width = 5.4, length = 8.8, color = rgb(122, 81, 239), accent = rgb(153, 249, 210), minutes = 60 },
}

local byId: {[string]: Spec} = {}
for _, car in cars do
	assert(not byId[car.id], "Duplicate garage car ID: " .. car.id)
	byId[car.id] = car
end

return { order = cars, byId = byId }
