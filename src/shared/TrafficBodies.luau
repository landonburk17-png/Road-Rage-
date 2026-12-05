--!strict
--[[ TrafficBodies: which car body each NPC driver wears on the road.

	The NPC traffic used to be plain boxes. Now TrafficService dresses every NPC in one of the
	collection's part-built bodies (CarBlueprints, through CarBody.build), so the jam looks like
	real cars. This catalog only says WHICH bodies; the sizes are Config.Traffic.Bodies.

	  Bodies   DriverPersonalities' `body` name -> the blueprints it may wear (picked at random).
	           `trailer` gives the body a semi trailer behind it; `cabin` is the share of the car's
	           length that its solid upper box (the cabin) covers.
	  Extra    more choices for one personality (the plain Commuter, so the jam has variety).
	  Skip     blueprint part names left off NPC cars: tiny trim nobody sees from the next lane, and
	           the props that make a collection car special (taxi sign, surfboards, racing stripes).
	           An NPC has about 50 parts instead of 70 to 90.
	  Lite     also left off when Config.Traffic.Bodies.Detail is "Lite" (about 35 parts a car).

	Only ordinary bodies belong here: rare collection bodies should stay rare on the road. ]]

local TrafficBodies = {}

export type Kind = { styles: { string }, cabin: number, trailer: boolean? }

TrafficBodies.Bodies = {
	Compact = { styles = { "Hatch" }, cabin = 0.6 },
	Sedan = { styles = { "Taxi", "Wagon" }, cabin = 0.5 },
	Sports = { styles = { "Coupe", "Muscle" }, cabin = 0.45 },
	Truck = { styles = { "Rig" }, cabin = 1, trailer = true },
	Bus = { styles = { "Bus" }, cabin = 0.92 },
} :: { [string]: Kind }

TrafficBodies.Extra = {
	Commuter = { "Hatch", "Pickup", "Van" },
} :: { [string]: { string } }

local function set(names: { string }): { [string]: boolean }
	local out = {}
	for _, name in names do
		out[name] = true
	end
	return out
end

TrafficBodies.Skip = set({
	-- Trim too small to see from another car.
	"Door seam", "Door handle", "Hub", "Headlamp bezel", "Sill", "Grille slat", "Mirror arm", "Axle",
	"Marker light", "Air horn", "Air horn bell", "Step", "Mud flap", "Stack guard", "Fifth wheel ramp",
	-- What makes the collection's version of the body special.
	"Checker", "Taxi sign", "Taxi sign base", "Surfboard", "Surfboard nose", "Surfboard tail",
	"Surfboard stripe", "Surfboard fin", "Second board", "Second board nose", "Second board tail",
	"Rack bar", "Rack foot", "Crate", "Tool box", "Parcel mark", "Stripe arrow", "Roof box",
	"Stop sign", "Stop sign rim", "Stop sign bar", "Sign board", "Warning light", "Rear warning light",
	"Wing", "Wing strut", "Wing end plate", "Side pipe", "Spoiler", "Spoiler leg", "Bonnet scoop",
	"Bonnet scoop front", "Stripe", "Bonnet stripe", "Roof stripe", "Side stripe",
})

TrafficBodies.Lite = set({
	"Fender front", "Fender rear", "Wheel arch", "Mirror", "Door pillar", "Exhaust", "Number plate",
	"Grille bar", "Rub rail", "Side intake", "Diffuser", "Splitter",
})

-- The blueprint name for one NPC. `roll` is a random integer source: roll(n) returns 1..n.
function TrafficBodies.pick(personalityId: string, body: string, roll: (number) -> number): (string, Kind)
	local kind = TrafficBodies.Bodies[body] or TrafficBodies.Bodies.Sedan
	local extra = TrafficBodies.Extra[personalityId]
	local count = #kind.styles + (if extra then #extra else 0)
	local index = roll(count)
	if index <= #kind.styles then
		return kind.styles[index], kind
	end
	return (extra :: { string })[index - #kind.styles], kind
end

return TrafficBodies
