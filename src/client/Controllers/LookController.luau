--[[
	LookController: 👀 free look, the chase camera unlocked from the car's heading (Landon 2026-12-10:
	"it's not easy to look behind so you should have a button that unlocks the camera so they can look
	behind without having to turn around"). Numbers in Config.FreeLook.

	The 👀 LOOK button (UI.Hud.look; the Z key on keyboards) toggles it:
	  * On: the camera swings StartYaw degrees round the car (180 = straight back, so you see the road
	    behind you and who just hit your 🛢️ oil) and stays there while you drive. Drag to look
	    anywhere: hold the right mouse button and move the mouse on a computer, or drag a finger on the
	    3D view on a phone (not on a button).
	  * Off: it eases back behind the car.
	It's a view and nothing else: steering, speed and input never change, and nothing goes to the server.

	How it fits the other cameras: the host's chase camera writes the camera at RenderPriority
	Camera + 1, with Focus on the point just ahead of the car. This binds at Camera + 2, keeps the
	host's distance and height and turns that boom round Focus by the eased yaw and pitch, pulled in
	front of walls the same way the host does (cars don't count, as for the host).
	EffectsController's shakes (Camera + 3) still land on top. First person (the phone) turns free look
	off, and in the party lobby LobbyController owns the camera, so this does nothing there.
]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local UI = require(script.Parent:WaitForChild("UI"))
local CarCabin = require(script.Parent:WaitForChild("CarCabin"))

local FL = Config.FreeLook
local player = Players.LocalPlayer
local C = UI.Colors
local L = UI.Hud

local Look = {}

local controllers = {}
local gui: ScreenGui
local action -- UI.actionButton
local on = false
local yaw, pitch = 0, 0 -- where the player points (radians, turned from the chase camera)
local shownYaw, shownPitch = 0, 0 -- eased toward yaw / pitch every frame
local dragging: InputObject? = nil -- the right mouse button or the finger that drags the view
local lastTouch: Vector3? = nil

-- The boom never drops below this angle over the car (it would sink into the traffic around you)
-- or tips past straight over it. Radians above the horizon, measured from the focus point.
local MIN_ELEVATION = math.rad(8)
local MAX_ELEVATION = math.rad(75)
local TAU = math.pi * 2

local function inLobby(): boolean
	local lobby = controllers.LobbyController
	if lobby and lobby.isShowing and lobby.isShowing() == true then
		return true
	end
	local hud = controllers.HudController
	local state = hud and hud.state
	return state ~= nil and state.lobby ~= nil and state.lobby.inLobby == true
end

local function firstPerson(): boolean
	local fp = controllers.FirstPersonController
	return fp ~= nil and fp.isActive ~= nil and fp.isActive() == true
end

local function refreshButton()
	if action then
		action.set("👀", if on then "BACK" else "LOOK", if on then C.Blue else C.Steel)
	end
end

local function stopDrag()
	if dragging and dragging.UserInputType == Enum.UserInputType.MouseButton2 then
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	end
	dragging = nil
	lastTouch = nil
end

local function setOn(value: boolean)
	if value == on then
		return
	end
	on = value
	if on then
		yaw = math.rad(FL.StartYaw)
		pitch = 0
	else
		-- Ease back the short way round, however far the drag turned it.
		shownYaw = (shownYaw + math.pi) % TAU - math.pi
		yaw, pitch = 0, 0
		stopDrag()
	end
	refreshButton()
end

function Look.toggle()
	setOn(not on)
end

function Look.isOn(): boolean
	return on
end

local function raycastParams(): RaycastParams
	-- Like the host's boom: walls and bridges pull the camera in, cars (players' and traffic) don't.
	local ignore = {}
	local rageCars = workspace:FindFirstChild("RageCars")
	if rageCars then
		table.insert(ignore, rageCars)
	end
	local addon = workspace:FindFirstChild("RoadRage")
	local traffic = (addon or workspace):FindFirstChild("TrafficCars")
	if traffic then
		table.insert(ignore, traffic)
	end
	if player.Character then
		table.insert(ignore, player.Character)
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	params.IgnoreWater = true
	return params
end

local function step(dt: number)
	if firstPerson() then
		-- The phone is up: you're looking at it, not round the car.
		setOn(false)
		shownYaw, shownPitch = 0, 0
		return
	end
	local k = 1 - math.exp(-FL.Blend * dt)
	shownYaw += (yaw - shownYaw) * k
	shownPitch += (pitch - shownPitch) * k
	if not on and math.abs(shownYaw) < 1e-3 and math.abs(shownPitch) < 1e-3 then
		shownYaw, shownPitch = 0, 0
		return -- at rest behind the car: the host's camera as it is
	end
	if inLobby() then
		-- Back in the garage bay: start the next drive looking ahead.
		setOn(false)
		shownYaw, shownPitch = 0, 0
		return
	end
	local camera = workspace.CurrentCamera
	if not camera or camera.CameraType ~= Enum.CameraType.Scriptable or not CarCabin.viewCar(player) then
		return
	end
	local focus = camera.Focus.Position
	local offset = camera.CFrame.Position - focus
	local dist = offset.Magnitude
	if dist < 1 then
		return
	end
	local flat = Vector3.new(offset.X, 0, offset.Z).Magnitude
	local baseYaw = math.atan2(offset.X, offset.Z)
	local baseElevation = math.atan2(offset.Y, flat)
	local a = baseYaw + shownYaw
	-- Clamp only what the drag adds: an angle the host already chose (a wall pulled it low) stays.
	local e = math.clamp(
		baseElevation + shownPitch,
		math.min(baseElevation, MIN_ELEVATION),
		math.max(baseElevation, MAX_ELEVATION)
	)
	local dir = Vector3.new(math.sin(a) * math.cos(e), math.sin(e), math.cos(a) * math.cos(e))
	local eye = focus + dir * dist
	local hit = workspace:Raycast(focus, eye - focus, raycastParams())
	if hit then
		eye = hit.Position + hit.Normal * 0.65
	end
	if (eye - focus).Magnitude < 1 then
		eye = focus + Vector3.new(0, 3, 0)
	end
	camera.CFrame = CFrame.lookAt(eye, focus)
end

local function drag(delta: Vector2)
	local rate = math.rad(FL.DragSpeed)
	-- Drag right turns the view right; drag up looks up (as Roblox's own camera does).
	yaw -= delta.X * rate
	pitch = math.clamp(pitch + delta.Y * rate, -math.rad(FL.MaxPitch), math.rad(FL.MaxPitch))
end

function Look.start(ctx)
	controllers = ctx or {}
	if not FL or not FL.Enabled then
		return
	end
	gui = UI.new("ScreenGui", {
		Name = "RoadRageLook",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	action = UI.actionButton({
		name = "FreeLook",
		icon = "👀",
		caption = "LOOK",
		key = FL.Key.Name,
		color = C.Steel,
		size = L.look.size,
		anchor = L.look.anchor,
		position = L.look.position,
		parent = root,
	})
	action.button.Activated:Connect(Look.toggle)
	refreshButton()

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed or not gui.Enabled then
			return
		end
		if input.KeyCode == FL.Key then
			Look.toggle()
			return
		end
		if not on or dragging then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			dragging = input
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition
		elseif input.UserInputType == Enum.UserInputType.Touch then
			dragging = input
			lastTouch = input.Position
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		local held = dragging
		if not on or not held then
			return
		end
		if held.UserInputType == Enum.UserInputType.MouseButton2 then
			if input.UserInputType == Enum.UserInputType.MouseMovement then
				drag(Vector2.new(input.Delta.X, input.Delta.Y))
			end
		elseif input == held and lastTouch then
			local moved = input.Position - lastTouch
			lastTouch = input.Position
			drag(Vector2.new(moved.X, moved.Y))
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		local held = dragging
		if held and (input == held or (held.UserInputType == Enum.UserInputType.MouseButton2 and input.UserInputType == Enum.UserInputType.MouseButton2)) then
			stopDrag()
		end
	end)
	-- Losing focus mid-drag (alt-tab) must never leave the mouse locked.
	UserInputService.WindowFocusReleased:Connect(stopDrag)
	GuiService.MenuOpened:Connect(stopDrag) -- the Esc menu can swallow the button's release

	-- Camera + 2: after the host's chase camera (Camera + 1), before EffectsController's shakes (+ 3).
	local broken = false
	RunService:BindToRenderStep("RoadRageFreeLook", Enum.RenderPriority.Camera.Value + 2, function(dt)
		if broken then
			return
		end
		local ok, err = pcall(step, dt)
		if not ok then
			-- Never leave someone stuck in a broken view: back to the chase camera for good.
			broken = true
			stopDrag()
			gui:Destroy()
			warn("[RoadRage] Free look turned off after an error: " .. tostring(err))
		end
	end)
end

return Look
