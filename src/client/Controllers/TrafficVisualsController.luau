--[[
	TrafficVisualsController: animates NPC brake lights, blinkers and hazards on this client.
	The server only flips attributes (Braking / Blinker / Hazard); blinking happens locally,
	so it costs no network traffic.
]]

local CollectionService = game:GetService("CollectionService")

local TAG = "RoadRageNPC"
local Lighting = game:GetService("Lighting")

local BRAKE_ON, BRAKE_OFF = Color3.fromRGB(255, 35, 35), Color3.fromRGB(110, 15, 15)
local TAIL_NIGHT = Color3.fromRGB(150, 18, 18) -- taillights at night when not braking (Neon, so it glows)
local AMBER_ON, AMBER_OFF = Color3.fromRGB(255, 170, 0), Color3.fromRGB(120, 70, 0)

local Visuals = {}

local function setBrakeLights(model: Instance)
	local on = model:GetAttribute("Braking") == true
	local night = Lighting:GetAttribute("RoadRageNight") == true
	for _, part in model:GetChildren() do
		if part.Name == "BrakeLight" and part:IsA("BasePart") then
			part.Color = if on then BRAKE_ON elseif night then TAIL_NIGHT else BRAKE_OFF
			part.Material = if on or night then Enum.Material.Neon else Enum.Material.SmoothPlastic
		end
	end
end

local function watch(model: Instance)
	setBrakeLights(model)
	model:GetAttributeChangedSignal("Braking"):Connect(function()
		setBrakeLights(model)
	end)
end

function Visuals.start()
	for _, model in CollectionService:GetTagged(TAG) do
		watch(model)
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(watch)
	Lighting:GetAttributeChangedSignal("RoadRageNight"):Connect(function()
		for _, model in CollectionService:GetTagged(TAG) do
			setBrakeLights(model)
		end
	end)

	task.spawn(function()
		local blinkOn = false
		while true do
			task.wait(0.35)
			blinkOn = not blinkOn
			for _, model in CollectionService:GetTagged(TAG) do
				local blinker = model:GetAttribute("Blinker") or 0
				local hazard = model:GetAttribute("Hazard") == true
				for _, part in model:GetChildren() do
					if part:IsA("BasePart") and (part.Name == "BlinkerL" or part.Name == "BlinkerR") then
						local active = hazard
							or (blinker == -1 and part.Name == "BlinkerL")
							or (blinker == 1 and part.Name == "BlinkerR")
						local lit = active and blinkOn
						local color = if lit then AMBER_ON else AMBER_OFF
						if part.Color ~= color then
							part.Color = color
							part.Material = if lit then Enum.Material.Neon else Enum.Material.SmoothPlastic
							-- On a mesh body the indicator is a hidden box that only shows while it's lit.
							if part:GetAttribute("HideOff") then
								part.Transparency = if lit then 0 else 1
							end
						end
					end
				end
			end
		end
	end)
end

return Visuals
