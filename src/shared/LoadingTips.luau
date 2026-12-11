--!strict
--[[
	LoadingTips: the lines the loading screen (ReplicatedFirst `RoadRage.LoadingScreen`) rotates
	while the server builds the world and the traffic fills in.

	Keep each tip true to what the game does today, short enough for two lines on a phone, and
	without a keyboard key (half the players are on touch screens). Emoji only up to Emoji 12.0.
	(The status line under the progress bar lives in the LoadingScreen script itself: it has to show
	before ReplicatedStorage has arrived.)
]]

local Config = require(script.Parent:WaitForChild("Config"))

local LoadingTips = {}

LoadingTips.Tips = {
	"Your RAGE meter fills while you play. Honking helps a little.",
	"Got a mic? Really yelling at the traffic fills your RAGE meter way faster.",
	"RAGE full? Hit Rage Mode: 12 seconds of cars blowing up and spinning out of your way.",
	"Don't like who you're stuck next to? Hit 🚨 SIREN and the traffic pulls over to let you past.",
	"Flip 🔍 Find someone and the traffic will bring you someone new to talk to.",
	"Roll your window down to toss 🍩 snacks to a neighbour. Or 💦 water balloons.",
	"Fender-bender blocking everyone? Honk together and the road clears.",
	"No mic? Quick chat says it for you.",
	"Driving pays 🔩 Bolts. Spend them on paint and mods for your cars.",
	"Crates, trade-ups and the dealership fill your GARAGE book. Collect every set.",
	"The Sunday Driver in the fast lane has never once used a blinker.",
	"Student Drivers stall. A lot. Give them room. Or don't.",
	"Brake Checkers can sense fear.",
	"The Merge Monster thinks your lane is a suggestion.",
}

-- The exits: open to everyone, or locked behind the City Pass (Config.CityPass, live while the pass
-- has an id). The old line promised open exits to players who then met the CITY CLOSED pile.
local cityPass = Config.Passes and Config.Passes.CityPass
local cityLocked = Config.CityPass ~= nil and Config.CityPass.Enabled and cityPass ~= nil and (cityPass.id or 0) ~= 0
table.insert(
	LoadingTips.Tips,
	10,
	if cityLocked
		then "The loop is free for everyone. Downtown and Uptown open with the 🔓 City Pass."
		else "Every exit is open. Take a ramp downtown and go find your friends."
)

-- Only while riding along is on (Config.Ride.Enabled, off for the 20-player playtest).
if Config.Ride.Enabled then
	table.insert(LoadingTips.Tips, 8, "Join a friend's party in the lobby and ride in their car.")
end

return LoadingTips
