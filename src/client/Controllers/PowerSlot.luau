--[[
	PowerSlot: the one ⚡ power slot on the HUD (Landon 2026-12-10, the Force Field "takes up your
	current item slot"). A helper module, not a controller: each power's controller registers its
	round button here, and only the EQUIPPED power's button shows, in one place (UI.Hud.power). A
	small SWAP chip beside it steps through the powers you own; a power's own key (L, X, O, N)
	equips it straight away. With no power owned, the first registered button shows (locked), and
	pressing it opens the shop.

	  PowerSlot.start(controllers)               once per controller start (idempotent)
	  PowerSlot.register(name, order, button, owned)   a power's round button and "do I own it?"
	  PowerSlot.equip(name) / PowerSlot.equipped()
	  PowerSlot.onChange(fn(newName, oldName))   e.g. the Laser disarms when it leaves the slot
	  PowerSlot.refresh()                        after ownership changes
	  PowerSlot.okToDropShield(): boolean        🛡️ while your Force Field is on, using another power
	                                             drops it, so the first press only warns; a second
	                                             press within a few seconds goes ahead
	  PowerSlot.toast(text, color)
	The slot only decides what shows; the server decides what each press does (and drops the Force
	Field when a power is used, PowerGuard.usingPower).
]]

local Players = game:GetService("Players")

local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local C = UI.Colors

local PowerSlot = {}

local controllers = {}
local started = false
local entries = {} -- { { name, order, button, owned } } sorted by order
local equippedName: string? = nil
local listeners = {}
local swap: TextButton? = nil
local dropAskedAt = 0

function PowerSlot.toast(text: string, color: Color3?)
	local hud = controllers.HudController
	if hud and hud.toast then
		hud.toast(text, color)
	end
end

local function ownedNames(): { string }
	local out = {}
	for _, entry in entries do
		if entry.owned() then
			table.insert(out, entry.name)
		end
	end
	return out
end

function PowerSlot.refresh()
	local owned = ownedNames()
	local has = false
	for _, name in owned do
		has = has or name == equippedName
	end
	if not has then
		local old = equippedName
		equippedName = owned[1]
		if old ~= equippedName then
			for _, fn in listeners do
				task.spawn(fn, equippedName, old)
			end
		end
	end
	local showing = equippedName or (entries[1] and entries[1].name)
	for _, entry in entries do
		entry.button.Visible = entry.name == showing
	end
	if swap then
		swap.Visible = #owned >= 2
	end
end

function PowerSlot.equip(name: string)
	if name == equippedName then
		return
	end
	for _, entry in entries do
		if entry.name == name and entry.owned() then
			local old = equippedName
			equippedName = name
			for _, fn in listeners do
				task.spawn(fn, name, old)
			end
			PowerSlot.refresh()
			return
		end
	end
end

function PowerSlot.equipped(): string?
	return equippedName
end

function PowerSlot.onChange(fn)
	table.insert(listeners, fn)
end

local function cycle()
	local owned = ownedNames()
	if #owned < 2 then
		return
	end
	local at = table.find(owned, equippedName or "") or 0
	PowerSlot.equip(owned[at % #owned + 1])
end

function PowerSlot.register(name: string, order: number, button: GuiObject, owned: () -> boolean)
	table.insert(entries, { name = name, order = order, button = button, owned = owned })
	table.sort(entries, function(a, b)
		return a.order < b.order
	end)
	PowerSlot.refresh()
end

function PowerSlot.shieldOn(): boolean
	local untilTime = player:GetAttribute("RoadRageShieldUntil")
	return typeof(untilTime) == "number" and untilTime > workspace:GetServerTimeNow()
end

function PowerSlot.okToDropShield(): boolean
	if not PowerSlot.shieldOn() then
		return true
	end
	if os.clock() - dropAskedAt < 3 then
		dropAskedAt = 0
		return true
	end
	dropAskedAt = os.clock()
	PowerSlot.toast("🛡️ Your Force Field is on. Press again to drop it and use this power.", C.Warning)
	return false
end

function PowerSlot.start(ctx)
	if ctx then
		controllers = ctx
	end
	if started then
		return
	end
	started = true
	local gui = UI.new("ScreenGui", {
		Name = "RoadRagePowerSlot",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	local slot = UI.Hud.power
	-- SWAP sits on the slot's lower left, like the key chips on the other round buttons.
	swap = UI.button({
		Name = "Swap",
		Text = "SWAP",
		TextScaled = false,
		TextSize = 11,
		Font = UI.Font,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(slot.position.X.Scale, slot.position.X.Offset - slot.size / 2 + 4, slot.position.Y.Scale, slot.position.Y.Offset + slot.size / 2 - 6),
		Size = UDim2.fromOffset(46, 22),
		BackgroundColor3 = C.PanelLight,
		Visible = false,
		Parent = root,
	})
	local corner = swap:FindFirstChildOfClass("UICorner")
	if corner then
		corner.CornerRadius = UDim.new(1, 0)
	end
	swap.Activated:Connect(cycle)
	PowerSlot.refresh()
end

return PowerSlot
