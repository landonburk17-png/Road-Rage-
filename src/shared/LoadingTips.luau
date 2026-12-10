--!strict
--[[
	LoadingTips: the lines the loading screen (ReplicatedFirst `RoadRage.LoadingScreen`) rotates
	while the server builds the world and the traffic fills in.

	Keep each tip true to what the game does today, short enough for two lines on a phone, and
	without a keyboard key (half the players are on touch screens). Emoji only up to Emoji 12.0.
	(The status line under the progress bar lives in the LoadingScreen script itself: it has to show
	before ReplicatedStorage has arrived.)
]]

local LoadingTips = {}

LoadingTips.Tips = {
	"Honk to vent. Every honk fills your RAGE meter.",
	"RAGE full? Hit Rage Mode and the traffic finally gets out of your way.",
	"Don't like who you're stuck next to? DRIVE AWAY and the lane ahead opens up.",
	"Flip 🔍 Find someone and the traffic will bring you someone new to talk to.",
	"Roll your window down to toss 🍩 snacks to a neighbour. Or 💦 water balloons.",
	"Fender-bender blocking everyone? Honk together and the road clears.",
	"No mic? Quick chat says it for you.",
	"Join a friend's party in the lobby and ride in their car.",
	"Driving pays 🔩 Bolts. Spend them on sabotage in the SHOP.",
	"Got sabotaged? Hit them back. Your revenge is free.",
	"Insurance bounces the next sabotage straight back at whoever sent it.",
	"Every exit is open. Take a ramp downtown and go find your friends.",
	"Crates, trade-ups and the dealership fill your GARAGE book. Collect every set.",
	"The Sunday Driver in the fast lane has never once used a blinker.",
	"Student Drivers stall. A lot. Give them room. Or don't.",
	"Brake Checkers can sense fear.",
	"The Merge Monster thinks your lane is a suggestion.",
}

return LoadingTips
