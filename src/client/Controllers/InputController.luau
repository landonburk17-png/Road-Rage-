--[[
	InputController: honk, rage, shop, quick chat, Drive Away, looking to chat, window, snack and balloon on keyboard, gamepad and the
	on-screen buttons.
	Key bindings live in Config.Controls.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))

local Input = {}

local controllers = nil
local lastHonk = 0

-- The host game's one RemoteEvent, when its horn is wired to ours (Config.Integration).
local function hostHornRemote(): RemoteEvent?
	local name = Config.Integration.HornRemoteName
	local remote = if name ~= "" then ReplicatedStorage:FindFirstChild(name) else nil
	return if remote and remote:IsA("RemoteEvent") then remote else nil
end

function Input.honk()
	if os.clock() - lastHonk < 0.22 then
		return
	end
	lastHonk = os.clock()
	-- With Road_Rage_V2's horn present, the HONK button blows that horn: everyone nearby hears it
	-- and sees "<name> honked!", and RageService counts it as one of our honks too. So phones need
	-- only one HONK button, and it does everything H does on a keyboard.
	local hostRemote = hostHornRemote()
	if hostRemote then
		hostRemote:FireServer(Config.Integration.HornAction)
	else
		Remotes.event("Honk"):FireServer()
	end
end

function Input.rage()
	local state = controllers.HudController.state
	if state and state.rageReady then
		Remotes.event("ActivateRage"):FireServer()
	else
		controllers.HudController.toast("Rage isn't full yet 😤 Honk, yell, or sit in traffic")
	end
end

-- Road_Rage_V2 binds H to its own horn, and RageService already turns that horn into one of our
-- honks (Config.Integration). Handling H here too would count every press twice.
local function hostHornOwnsKey(): boolean
	return Config.Controls.Honk == Enum.KeyCode.H and hostHornRemote() ~= nil
end

function Input.start(ctx)
	controllers = ctx
	local keys = Config.Controls
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return -- typing in chat, clicking a button, etc.
		end
		local key = input.KeyCode
		if key == keys.Honk and hostHornOwnsKey() then
			return -- the host game's horn already honks on this key, and the server counts it for us
		end
		if key == keys.Honk or key == keys.GamepadHonk then
			Input.honk()
		elseif key == keys.Rage or key == keys.GamepadRage then
			Input.rage()
		elseif key == keys.Shop or key == keys.GamepadShop then
			controllers.ShopController.toggle()
		elseif Config.Jam.Enabled and controllers.JamController then
			local jam = controllers.JamController
			local line = if jam.isChatOpen() then jam.lineForKey(key) else nil
			if line then
				jam.sendLine(line)
			elseif key == keys.QuickChat or key == keys.GamepadQuickChat then
				jam.toggleChat()
			elseif key == keys.DriveAway or key == keys.GamepadDriveAway then
				jam.driveAway()
			elseif key == keys.Window or key == keys.GamepadWindow then
				jam.toggleWindow()
			elseif key == keys.Seek or key == keys.GamepadSeek then
				jam.toggleSeek()
			elseif key == keys.PassSnack then
				jam.passNearest("snack")
			elseif key == keys.Balloon then
				jam.passNearest("balloon")
			end
		end
	end)
end

return Input
