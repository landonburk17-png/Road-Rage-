--[[
	CityPassController: what a player without the City Pass sees at the ways into the cities
	(CityPassService closes them; Config.CityPass, Config.Passes.CityPass).

	The server publishes the spots once on ReplicatedStorage.RoadRageCityPass (attribute Spots, JSON):
	per entry its wall (centre, heading, half width) and, on an exit, the cars of the pile. This device
	builds the pile from the same bodies the traffic wears, with a CITY CLOSED board over the wall,
	as local copies (anchored, no collision, no queries, no touches): nothing goes over the network
	and nothing here can stop a car (the server's invisible walls do that). The piles are shown only
	while this player has no pass and isn't riding in a pass owner's car, so owners see an open road.

	Near a pile or wall a 🔓 UNLOCK CITIES button opens Roblox's purchase prompt for the pass. The
	client never decides anything: PassService asks Roblox after the prompt and sets Pass_CityPass.
]]

local HttpService = game:GetService("HttpService")
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local CarBody = require(Shared:WaitForChild("CarBody"))
local UI = require(script.Parent:WaitForChild("UI"))

local CityPass = {}

local CFG = Config.CityPass
local PASS_ATTR = "Pass_CityPass"
local STYLES = { "Hatch", "Wagon", "Taxi", "Pickup", "Van", "Coupe", "Muscle" }
local PAINTS = {
	Color3.fromRGB(196, 40, 40), Color3.fromRGB(235, 235, 230), Color3.fromRGB(30, 34, 44),
	Color3.fromRGB(46, 98, 196), Color3.fromRGB(150, 155, 162), Color3.fromRGB(235, 190, 40),
	Color3.fromRGB(40, 120, 70), Color3.fromRGB(120, 70, 40),
}
local SCALE = 1.25 -- the traffic's size (Config.Traffic.Bodies.Scale for ordinary cars)

local player = Players.LocalPlayer
local folder: Folder? = nil
local spots = {} -- every wall: { centre, forward, right, half }, for the button's check
local passId = 0

local function noTouch(model: Instance)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = true
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
		end
	end
end

local function buildCar(parent: Instance, data)
	local x, y, z, yaw, pick = data[1], data[2], data[3], data[4], data[5]
	if type(x) ~= "number" or type(yaw) ~= "number" then
		return
	end
	local style = STYLES[(pick % #STYLES) + 1]
	local paint = PAINTS[(math.floor(pick / 7) % #PAINTS) + 1]
	local model = Instance.new("Model")
	model.Name = "PileCar"
	local root = Instance.new("Part")
	root.Name = "Root"
	root.Transparency = 1
	root.Size = Vector3.new(1, 1, 1)
	root.Anchored = true
	-- The body's chassis centre sits -CarBody.GROUND above the road.
	root.CFrame = CFrame.new(x, y - CarBody.GROUND * SCALE, z) * CFrame.Angles(0, yaw, 0)
	root.Parent = model
	model.PrimaryPart = root
	CarBody.build(model, { body = style, color = paint, accent = paint, finish = "Gloss" }, root, { scale = SCALE, props = false })
	noTouch(model)
	model.Parent = parent
end

local function buildBoard(parent: Instance, wall)
	local cx, cy, cz, fx, fz, half = wall[1], wall[2], wall[3], wall[4], wall[5], wall[6]
	local centre = Vector3.new(cx, cy, cz)
	local forward = Vector3.new(fx, 0, fz)
	local width = math.clamp(half * 2 - 2, 12, 40)
	local board = Instance.new("Part")
	board.Name = "CityClosedBoard"
	board.Size = Vector3.new(width, 6, 0.6)
	board.Color = Color3.fromRGB(150, 25, 25)
	board.Material = Enum.Material.SmoothPlastic
	board.CFrame = CFrame.lookAt(centre, centre + forward) + Vector3.new(0, 16, 0)
	for _, side in { -1, 1 } do
		local post = Instance.new("Part")
		post.Name = "Post"
		post.Size = Vector3.new(0.8, 16, 0.8)
		post.Color = Color3.fromRGB(60, 62, 70)
		post.CFrame = board.CFrame * CFrame.new(side * (width / 2 - 0.5), -8, 0.6)
		post.Parent = parent
	end
	-- The driver comes from behind the wall's heading, so the words go on its Back face.
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Back
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 30
	gui.LightInfluence = 0
	gui.Parent = board
	UI.new("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 0.6),
		Font = UI.DisplayFont,
		TextScaled = true,
		TextColor3 = Color3.new(1, 1, 1),
		Text = "🚧 CITY CLOSED 🚧",
		Parent = gui,
	})
	UI.new("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0, 0.6),
		Size = UDim2.fromScale(1, 0.38),
		Font = UI.Font,
		TextScaled = true,
		TextColor3 = UI.Colors.Accent,
		Text = "🔓 The City Pass opens it",
		Parent = gui,
	})
	board.Parent = parent
end

-- Whether this player gets through: their own pass, or riding in a pass owner's car.
local function hasAccess(): boolean
	-- A passenger goes where the driver's car may go (the walls only look at the car), whatever pass
	-- the passenger has.
	local rideIn = player:GetAttribute("RideIn")
	if rideIn ~= nil and rideIn ~= 0 then
		local driver = if type(rideIn) == "number" then Players:GetPlayerByUserId(rideIn) else nil
		return driver ~= nil and driver:GetAttribute(PASS_ATTR) == true
	end
	return player:GetAttribute(PASS_ATTR) == true
end

local button: TextButton? = nil

local function buildButton()
	local gui = Instance.new("ScreenGui")
	gui.Name = "RoadRageCityPass"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = false
	gui.Parent = player:WaitForChild("PlayerGui")
	local price = Config.Passes.CityPass.PriceRobux or 100
	button = UI.button({
		Name = "UnlockCities",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 70),
		Size = UDim2.fromOffset(250, 46),
		BackgroundColor3 = UI.Colors.Robux,
		Text = string.format("🔓 UNLOCK CITIES  R$%d", price),
		Visible = false,
		Parent = gui,
	})
	button.Activated:Connect(function()
		if passId > 0 then
			pcall(function()
				MarketplaceService:PromptGamePassPurchase(player, passId)
			end)
		end
	end)
end

local function refresh()
	local open = hasAccess()
	if folder then
		folder.Parent = if open then nil else workspace
	end
	if not button then
		return
	end
	local near = false
	if not open then
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		local here = if root then (root :: BasePart).Position else workspace.CurrentCamera.Focus.Position
		-- Only on the entry itself: within PromptReach along it and inside its width, so driving past
		-- on the loop beside an exit doesn't show it.
		for _, spot in spots do
			local offset = here - spot.centre
			if math.abs(offset:Dot(spot.forward)) < CFG.PromptReach and math.abs(offset:Dot(spot.right)) < spot.half + 6 then
				near = true
				break
			end
		end
	end
	button.Visible = near
end

local function load(info: Instance)
	passId = info:GetAttribute("PassId") or 0
	local ok, data = pcall(HttpService.JSONDecode, HttpService, info:GetAttribute("Spots") or "[]")
	if not ok or type(data) ~= "table" then
		warn("[RoadRage] City Pass: couldn't read the closed spots")
		return
	end
	local root = Instance.new("Folder")
	root.Name = "RoadRageCityPassPiles" -- made on this device, so nothing in it replicates
	for _, entry in data do
		local wall = entry.wall
		if type(wall) == "table" and type(wall[1]) == "number" then
			local forward = Vector3.new(wall[4], 0, wall[5])
			forward = if forward.Magnitude > 1e-3 then forward.Unit else Vector3.zAxis
			table.insert(spots, {
				centre = Vector3.new(wall[1], wall[2], wall[3]),
				forward = forward,
				right = forward:Cross(Vector3.yAxis),
				half = wall[6] or 10,
			})
			if entry.kind == "exit" then
				local pile = Instance.new("Model")
				pile.Name = "Pile"
				for _, car in entry.cars or {} do
					local built, err = pcall(buildCar, pile, car)
					if not built then
						warn("[RoadRage] City Pass pile car: " .. tostring(err))
					end
				end
				buildBoard(pile, wall)
				noTouch(pile)
				pile.Parent = root
			end
		end
	end
	folder = root
	buildButton()
	player:GetAttributeChangedSignal(PASS_ATTR):Connect(refresh)
	player:GetAttributeChangedSignal("RideIn"):Connect(refresh)
	refresh()
	task.spawn(function()
		while true do
			task.wait(0.5)
			refresh()
		end
	end)
end

function CityPass.start(_controllers)
	if not (CFG and CFG.Enabled) then
		return
	end
	-- Only made when the lock is live on this server (a pass id, a map with cities).
	local info = ReplicatedStorage:FindFirstChild("RoadRageCityPass")
	-- (Built in its own thread: a few dozen car bodies shouldn't hold up the controllers after this one.)
	if info then
		task.spawn(load, info)
		return
	end
	local connection
	connection = ReplicatedStorage.ChildAdded:Connect(function(child)
		if child.Name == "RoadRageCityPass" then
			connection:Disconnect()
			task.spawn(load, child)
		end
	end)
end

return CityPass
