--[[
	PowerSlot: the one ⚡ power slot on the HUD. A helper module, not a controller: each power's
	controller registers its round button here, and only one button shows, in one place
	(UI.Hud.power).

	ONE power is equipped at a time, and the SERVER decides which (PowerLoadout, the Player attribute
	RoadRagePower; Landon 2026-12-10: "you should only be able to use one at a time with having to
	swap out what you have equipped through a menu"). There is no swap on the HUD: you change it with
	EQUIP in the ⚡ POWERS shop (PowerSlot.equip asks the server). A power's key (L, X, O, N) works
	only while that power is the one showing. With no power owned, the first registered button shows
	(locked), and pressing it opens the shop.

	One exception shows another button for a while: `forced` (the 😈 free Laser shot back after
	someone blasted you shows the LASER button until it is used or runs out, whatever is equipped).

	  PowerSlot.start(controllers)                         once per controller start (idempotent)
	  PowerSlot.register(name, order, button, owned, forced?)   a power's round button, "may I use
	                                                       it?" and "show it now anyway?"
	  PowerSlot.equipped()      the server's choice (RoadRagePower), or nil
	  PowerSlot.showing()       what the slot shows right now
	  PowerSlot.active(name)    is this power's button the one showing (its key may act)?
	  PowerSlot.equip(name)     ask the server to equip it (the shop's EQUIP button)
	  PowerSlot.swapWait()      seconds before the server allows the next swap on the road (0 = now)
	  PowerSlot.onChange(fn(newName, oldName))   the showing power changed (the Laser disarms)
	  PowerSlot.refresh()                        after ownership changes
	  PowerSlot.toast(text, color)
	The slot only decides what shows; the server decides what each press does.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Remotes"))

local player = Players.LocalPlayer

local PowerSlot = {}

local controllers = {}
local started = false
local entries = {} -- { { name, order, button, owned, forced } } sorted by order
local shown: string? = nil
local listeners = {}

function PowerSlot.toast(text: string, color: Color3?)
	local hud = controllers.HudController
	if hud and hud.toast then
		hud.toast(text, color)
	end
end

function PowerSlot.equipped(): string?
	local name = player:GetAttribute("RoadRagePower")
	return if type(name) == "string" then name else nil
end

local function pick(): string?
	for _, entry in entries do
		if entry.forced and entry.forced() then
			return entry.name
		end
	end
	local equipped = PowerSlot.equipped()
	for _, entry in entries do
		if entry.name == equipped and entry.owned() then
			return entry.name
		end
	end
	-- Nothing equipped that you own: the first button, locked (it opens the shop).
	for _, entry in entries do
		if entry.owned() then
			return nil -- owned but not equipped yet: the server equips one in a moment
		end
	end
	return entries[1] and entries[1].name
end

function PowerSlot.refresh()
	local old = shown
	shown = pick()
	for _, entry in entries do
		entry.button.Visible = entry.name == shown
	end
	if old ~= shown then
		for _, fn in listeners do
			task.spawn(fn, shown, old)
		end
	end
end

function PowerSlot.showing(): string?
	return shown
end

function PowerSlot.active(name: string): boolean
	return shown == name
end

function PowerSlot.equip(name: string)
	Remotes.event("PowerEquip"):FireServer("equip", name)
end

function PowerSlot.swapWait(): number
	local at = player:GetAttribute("RoadRagePowerSwapAt")
	if typeof(at) ~= "number" then
		return 0
	end
	return math.max(0, at - workspace:GetServerTimeNow())
end

function PowerSlot.onChange(fn)
	table.insert(listeners, fn)
end

function PowerSlot.register(name: string, order: number, button: GuiObject, owned: () -> boolean, forced: (() -> boolean)?)
	table.insert(entries, { name = name, order = order, button = button, owned = owned, forced = forced })
	table.sort(entries, function(a, b)
		return a.order < b.order
	end)
	PowerSlot.refresh()
end

function PowerSlot.shieldOn(): boolean
	local untilTime = player:GetAttribute("RoadRageShieldUntil")
	return typeof(untilTime) == "number" and untilTime > workspace:GetServerTimeNow()
end

function PowerSlot.start(ctx)
	if ctx then
		controllers = ctx
	end
	if started then
		return
	end
	started = true
	player:GetAttributeChangedSignal("RoadRagePower"):Connect(PowerSlot.refresh)
	PowerSlot.refresh()
	-- A `forced` button can end with no attribute changing (the revenge window just runs out), so
	-- check a few times a second whether the slot should show something else.
	task.spawn(function()
		while true do
			task.wait(0.25)
			if pick() ~= shown then
				PowerSlot.refresh()
			end
		end
	end)
end

return PowerSlot
