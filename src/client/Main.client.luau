--[[
	Road Rage client entry point. Starts each controller in order.
	Every controller receives a table of all controllers so they can call each other
	(e.g. InputController -> ShopController.toggle()). start() must not yield for long.
]]

local Controllers = script.Parent:WaitForChild("Controllers")

local ORDER = {
	"HudController",
	"ShopController",
	"EffectsController",
	"InputController",
	"VoiceRageController",
	"TrafficVisualsController",
	"WorldController",
	"AmbientController",
	"ParkadeController",
	"LotLifeController",
	"StreetTrafficController",
	"CityPassController", -- 🔓 stopped traffic at the city entries for players without the City Pass, and its UNLOCK button
	"RoadsideEventController",
	"RideController",
	"JamController",
	"AutoDriveController",
	"LobbyController",
	"PhoneController",
	"FirstPersonController",
	"CustomizeController",
	"DriverAvatarController",
	"CarFxController",
	"CarSoundController", -- 🚗 engines that rev with your throttle, and crash sounds
	"SoundController", -- 🔊 event sounds, clicks, traffic ambience, the radio, and the SOUND panel
	"LaserController", -- 🔫 the Laser Blaster power: hover outline, click / tap to blast any car (Config.Powers.Laser)
	"ShieldController", -- 🛡️ the Force Field power: FIELD button, the bubble round shielded cars (Config.Powers.Shield)
	"OilController", -- 🛢️ the Oil Slick power: OIL button, the puddles everyone sees (Config.Powers.Oil)
	"SirenController", -- 🚨 the Used Police Siren boost: light bar and siren on any car whose F boost just went off (Config.Boosts)
	"LookController", -- 👀 free look: swing the chase camera round to look behind (Config.FreeLook)
	"BombController", -- 💣 the Bomb power: aim ring, throw where you click / tap, the ticking bomb everyone sees (Config.Powers.Bomb)
	"OilCannonController", -- 🛢️ the Oil Cannon item: aim ring, fire where you click / tap, the glob of oil everyone sees fly (Config.Powers.OilCannon)
	"TutorialController", -- new-player coach cards; last, so every HUD piece it points at already exists
}

local loaded = {}
for _, name in ORDER do
	local ok, result = pcall(require, Controllers:WaitForChild(name))
	if ok then
		loaded[name] = result
	else
		warn("[RoadRage] Couldn't load " .. name .. ": " .. tostring(result))
	end
end

for _, name in ORDER do
	local controller = loaded[name]
	if controller and controller.start then
		local ok, err = pcall(controller.start, loaded)
		if not ok then
			warn("[RoadRage] " .. name .. ".start failed: " .. tostring(err))
		end
	end
end

-- Tells the loading screen (ReplicatedFirst RoadRage.LoadingScreen) that every controller has
-- started. A local attribute: it never leaves this device.
game:GetService("Players").LocalPlayer:SetAttribute("RoadRageClientReady", true)
