--[[
	Road Rage server entry point. Boots every service in dependency order.

	Each service may define:
	  init()  - set up state; must not yield for long
	  start() - connect remotes and run loops (runs in its own thread, may loop forever)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
require(Shared:WaitForChild("Remotes")) -- creates the RemoteEvents before anything else needs them

-- The map copy saved for Studio's editor (EditPreview) goes before anything builds or measures the
-- world, so play always gets a fresh map from the current code.
require(script.Parent:WaitForChild("EditPreview")).clear()

local Services = script.Parent:WaitForChild("Services")
require(Services:WaitForChild("DemoMapBuilder")).buildIfMissing()

local ORDER = {
	"PlaytestService", -- first, and it starts itself in init(): the monitor and /bug keep working if a later service fails to boot (Config.Playtest)
	"SeatHudService", -- turns off Roblox's own VehicleSeat speedometer bar on every seat (Config.Vehicle.HideSeatHud)
	"DataService",
	"TrafficService",
	"CityService",
	"CityPassService", -- 🔓 the City Pass: walls and stopped traffic close the cities to players without it (Config.CityPass)
	"WorldService",
	"ParkadeService", -- needs TrafficService (the garage doors) and waits for WorldService's scenery
	"RageService",
	"SabotageService",
	"JamService",
	"RideService",
	"MatchService",
	"AutoDriveService",
	"LobbyService",
	"JamPayService",
	"MilesService", -- 🏁 miles driven: measured from the server-simulated car, "Miles" leaderstat, global top boards (Config.Miles)
	"RoadsideEventService",
	"CyclistService",
	"TutorialService", -- the new-player tutorial: who gets it, the honk check, the free first rage, the saved result
	"StateService",
	"PhoneService",
	"TextsService", -- the phone's private chats on TextChatService (needs PhoneService: registerAction, shutsOut)
	"ArcadeService", -- 🕹️ the phone's Arcade: skill games that pay Bolts from a score the server replays (Config.Arcade)
	"CustomizeService", -- paint, rims, underglow, horn, tuning per car (dresses cars through GarageService)
	"PassService", -- game passes (VIP, Pro Paint) and the Starter Pack (Config.Passes)
	"LaserService", -- 🔫 the Laser Blaster power: shoot any car, NPC or player, and it blows up (Config.Powers.Laser)
	"ShieldService", -- 🛡️ the Force Field power: immune to every power while you keep pressing it (Config.Powers.Shield)
	"OilService", -- 🛢️ the Oil Slick power: a puddle behind your car that spins out NPC and player cars (Config.Powers.Oil)
	"BombService", -- 💣 the Bomb power: thrown where you click, ticks, then blows up every car near it (Config.Powers.Bomb)
	"OilCannonService", -- 🛢️ the Oil Cannon item: fired like the Bomb, leaves an Oil Slick puddle where it lands (Config.Powers.OilCannon)
	"RampageService", -- 🤬 what Rage Mode does to the cars around you: NPC cars blow up and spin out, players spin out (Config.Rage.Rampage)
	"PowerLoadout", -- ⚡ the one equipped power: EQUIP from the POWERS shop, saved, a swap cooldown (Config.Powers.Slot)
	"ItemUpgrades", -- ⬆️ item and boost levels 1-4: each level below the top adds to the cooldown (Config.ItemLevels)
	"SettingsService", -- 🔊 each player's sound volumes (saved in their profile) and the SoundGroups
}

local services = {}
for _, name in ORDER do
	services[name] = require(Services:WaitForChild(name))
end

for _, name in ORDER do
	local service = services[name]
	if service.init then
		service.init()
	end
end

for _, name in ORDER do
	local service = services[name]
	if service.start then
		task.spawn(service.start)
	end
end

print("[RoadRage] Server started")
