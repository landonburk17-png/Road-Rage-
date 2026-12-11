--[[
	ShieldController: the 🛡️ Force Field on this device (server half: ShieldService; numbers in
	Config.Powers.Shield).

	The 🛡️ FIELD button is one of the powers in the ⚡ power slot (PowerSlot, UI.Hud.power): it shows
	while the Force Field is the power you equipped in the ⚡ POWERS shop, and the N key works only then. It comes first in the slot, so a player who owns no power
	sees a locked FIELD, the cheap one, and pressing it opens the shop on its card.
	  * Off: "FIELD". A press turns it on (unless you just used a power: the server says how long).
	  * On: the minutes and seconds left ("4:32"), turning amber and pulsing for the last
	    WarnBefore seconds. A press does nothing until it has run out (the server says how long left).
	Every device draws a shimmering bubble round every shielded car (the Player attribute
	RoadRageShieldUntil, server time), so attackers can see who is off limits.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))
local PowerSlot = require(script.Parent:WaitForChild("PowerSlot"))

local SC = Config.Powers.Shield
local player = Players.LocalPlayer
local C = UI.Colors
local L = UI.Hud

local Shield = {}

local controllers = {}
local remote: RemoteEvent
local action -- UI.actionButton
local folder: Folder
local bubbles = {} -- [Player] = { part, car }

local OFF = UI.darken(C.Blue, 0.35)
local ON = C.Blue
local LOCKED = UI.darken(C.Steel, 0.2)

local function owned(): boolean
	return player:GetAttribute("RoadRageShield") == true
end

local function leftFor(who: Player): number
	local untilTime = who:GetAttribute("RoadRageShieldUntil")
	if typeof(untilTime) ~= "number" then
		return 0
	end
	return math.max(0, untilTime - workspace:GetServerTimeNow())
end

local function refreshButton()
	if not action then
		return
	end
	local left = leftFor(player)
	if not owned() then
		action.set("🛡️", "FIELD", LOCKED)
	elseif left > 0 then
		local warn = left <= SC.WarnBefore
		local shown = math.ceil(left)
		local text = string.format("%d:%02d", shown // 60, shown % 60)
		-- The last seconds blink amber: it is about to go.
		local blink = warn and (os.clock() % 0.8) < 0.4
		action.set("🛡️", text, if blink then C.Warning elseif warn then UI.darken(C.Warning, 0.3) else ON)
	else
		-- ⬆️ Below the top level it recharges after running out (ShieldService, Config.ItemLevels).
		local readyAt = player:GetAttribute("RoadRageShieldReadyAt")
		local wait = if typeof(readyAt) == "number" then readyAt - workspace:GetServerTimeNow() else 0
		if wait > 0 then
			action.set("🛡️", string.format("%ds", math.ceil(wait)), LOCKED)
		else
			action.set("🛡️", "FIELD", OFF)
		end
	end
end

local function press()
	if not owned() then
		local shop = controllers.ShopController
		if shop and shop.openPower then
			shop.openPower("Shield")
		end
		return
	end
	remote:FireServer("press")
end

local function carOf(who: Player): Model?
	local rageCars = workspace:FindFirstChild("RageCars")
	if not rageCars then
		return nil
	end
	for _, car in rageCars:GetChildren() do
		if car:IsA("Model") and car:GetAttribute("DriverId") == who.UserId then
			return car
		end
	end
	return nil
end

local function dropBubble(who: Player)
	local bubble = bubbles[who]
	if bubble then
		bubble.part:Destroy()
		bubbles[who] = nil
	end
end

-- Which cars get a bubble: four times a second is plenty.
local function scan()
	for _, who in Players:GetPlayers() do
		local car = if leftFor(who) > 0 then carOf(who) else nil
		local bubble = bubbles[who]
		if not car then
			dropBubble(who)
		elseif not bubble or bubble.car ~= car then
			dropBubble(who)
			local size = car:GetExtentsSize()
			local part = Instance.new("Part")
			part.Name = "ForceField"
			part.Shape = Enum.PartType.Ball
			local d = math.max(size.X, size.Z) + 3
			part.Size = Vector3.new(d, d, d)
			part.Anchored = true
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
			part.CastShadow = false
			part.Material = Enum.Material.ForceField
			part.Color = SC.BubbleColor
			part.Transparency = 0.15
			part.Parent = folder
			bubbles[who] = { part = part, car = car }
		end
	end
	for who in bubbles do
		if not who.Parent then
			dropBubble(who)
		end
	end
end

function Shield.start(ctx)
	controllers = ctx or {}
	if not SC.Enabled then
		return
	end
	remote = Remotes.event("Shield")
	folder = Instance.new("Folder")
	folder.Name = "RoadRageShields"
	folder.Parent = workspace
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageShield",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	action = UI.actionButton({
		icon = "🛡️",
		caption = "FIELD",
		key = SC.Key.Name,
		color = LOCKED,
		size = L.power.size,
		anchor = L.power.anchor,
		position = L.power.position,
		parent = root,
	})
	action.button.Activated:Connect(press)
	refreshButton()
	PowerSlot.start(ctx)
	PowerSlot.register("Shield", 0, action.button, owned)
	player:GetAttributeChangedSignal("RoadRageShield"):Connect(function()
		PowerSlot.refresh()
		refreshButton()
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if input.KeyCode == SC.Key and not processed and gui.Enabled and PowerSlot.active("Shield") then
			press()
		end
	end)
	Players.PlayerRemoving:Connect(dropBubble)

	local lastScan = 0
	RunService.RenderStepped:Connect(function()
		if os.clock() - lastScan > 0.25 then
			lastScan = os.clock()
			scan()
			refreshButton()
		end
		for _, bubble in bubbles do
			if bubble.car.Parent then
				bubble.part.CFrame = CFrame.new(bubble.car:GetPivot().Position)
			end
		end
	end)
end

return Shield
