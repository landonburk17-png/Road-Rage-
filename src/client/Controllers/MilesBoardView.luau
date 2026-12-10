--[[
	MilesBoardView: the 🏆 TOP DRIVERS board (Config.Miles), opened from the party lobby.

	Three tabs: THIS WEEK and ALL TIME are the global top boards, THIS SERVER is everyone here. All
	of it is read, never asked for: MilesService publishes the global boards as JSON attributes on
	ReplicatedStorage.RoadRageMiles (with everyone in this server already folded in at their live
	totals), and each player's own totals as Player attributes (RoadRageMiles, RoadRageMilesWeek).
	Your own row is amber, and the footer always shows your totals, on the board or not.

	A helper, not a controller: LobbyController calls MilesBoardView.toggle(itsScreen), so the board
	hides with the lobby screen. Built with UI.luau (glass panel, buttons, modal backdrop).
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local UI = require(script.Parent:WaitForChild("UI"))

local MC = Config.Miles
local C = UI.Colors
local player = Players.LocalPlayer
local isTouch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

local AMBER = C.Accent
local MEDALS = { "🥇", "🥈", "🥉" }

-- Design sizes (design pixels on the lobby's canvas)
local S = if isTouch
	then { w = 330, h = 330, title = 18, tab = 26, row = 26, name = 12, small = 10, avatar = 20, pad = 8 }
	else { w = 470, h = 560, title = 30, tab = 38, row = 40, name = 17, small = 13, avatar = 30, pad = 14 }

local MilesBoardView = {}

local panel: Frame? = nil
local backdrop: TextButton? = nil
local list: ScrollingFrame
local subtitle: TextLabel
local footer: TextLabel
local tabButtons: { [string]: TextButton } = {}
local tab = "week"
local alive = 0 -- bumps on every open, so an old refresh loop stops

local TABS = {
	{ id = "week", label = "THIS WEEK" },
	{ id = "allTime", label = "ALL TIME" },
	{ id = "server", label = "THIS SERVER" },
}

local function folder(): Instance?
	return ReplicatedStorage:FindFirstChild("RoadRageMiles")
end

local function fmt(miles: number): string
	if miles >= 1000 then
		local whole = tostring(math.floor(miles))
		return (whole:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")) .. " mi"
	end
	return string.format("%.1f mi", miles)
end

local function decode(attr: string): { { id: number, name: string, miles: number } }
	local f = folder()
	local raw = f and f:GetAttribute(attr)
	if typeof(raw) ~= "string" then
		return {}
	end
	local ok, rows = pcall(HttpService.JSONDecode, HttpService, raw)
	if not ok or typeof(rows) ~= "table" then
		return {}
	end
	local out = {}
	for _, row in rows do
		if typeof(row) == "table" and typeof(row.id) == "number" and typeof(row.miles) == "number" then
			table.insert(out, { id = row.id, name = if typeof(row.name) == "string" then row.name else "Driver", miles = row.miles })
		end
	end
	return out
end

local function serverRows()
	local rows = {}
	for _, p in Players:GetPlayers() do
		local miles = p:GetAttribute("RoadRageMiles")
		if typeof(miles) == "number" then
			table.insert(rows, { id = p.UserId, name = p.DisplayName, miles = miles })
		end
	end
	table.sort(rows, function(a, b)
		if a.miles ~= b.miles then
			return a.miles > b.miles
		end
		return a.id < b.id
	end)
	return rows
end

local function resetText(): string
	local f = folder()
	local ends = f and f:GetAttribute("WeekEnds")
	if typeof(ends) ~= "number" then
		return "Resets every Monday"
	end
	local left = math.max(0, ends - workspace:GetServerTimeNow()) -- server time: a device clock can be wrong
	local days = math.floor(left / 86400)
	local hours = math.floor((left % 86400) / 3600)
	return if days > 0 then string.format("Resets in %dd %dh", days, hours) else string.format("Resets in %dh %dm", hours, math.floor((left % 3600) / 60))
end

local function row(rank: number, data, order: number)
	local mine = data.id == player.UserId
	local frame = UI.new("Frame", {
		Name = "Row" .. rank,
		BackgroundColor3 = if mine then AMBER else C.PanelLight,
		BackgroundTransparency = if mine then 0.75 else 0.35,
		BorderSizePixel = 0,
		Size = UDim2.new(1, -6, 0, S.row),
		LayoutOrder = order,
		Parent = list,
	})
	UI.corner(UI.Radius.S).Parent = frame
	local rankWidth = math.floor(S.row * 1.1)
	UI.label({
		Text = MEDALS[rank] or ("#" .. rank),
		TextScaled = false,
		TextSize = S.name,
		Font = UI.NumberFont,
		TextColor3 = if mine then AMBER else C.Muted,
		Size = UDim2.new(0, rankWidth, 1, 0),
		Parent = frame,
	})
	local avatar = UI.new("ImageLabel", {
		BackgroundColor3 = C.Steel,
		BorderSizePixel = 0,
		Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=48&h=48", data.id),
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, rankWidth, 0.5, 0),
		Size = UDim2.fromOffset(S.avatar, S.avatar),
		Parent = frame,
	})
	UI.round().Parent = avatar
	local nameX = rankWidth + S.avatar + 8
	local milesWidth = if isTouch then 90 else 130
	UI.label({
		Text = data.name .. (if mine then "  (you)" else ""),
		TextScaled = false,
		TextSize = S.name,
		Font = UI.BodyFont,
		TextColor3 = if mine then AMBER else C.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(nameX, 0),
		Size = UDim2.new(1, -(nameX + milesWidth + 8), 1, 0),
		Parent = frame,
	})
	UI.label({
		Text = fmt(data.miles),
		TextScaled = false,
		TextSize = S.name,
		Font = UI.NumberFont,
		TextColor3 = if mine then AMBER else C.Text,
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -10, 0, 0),
		Size = UDim2.new(0, milesWidth, 1, 0),
		Parent = frame,
	})
end

local function render()
	if not panel then
		return
	end
	for _, child in list:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	for id, b in tabButtons do
		b.BackgroundColor3 = if id == tab then AMBER else C.Steel
		b.TextColor3 = if id == tab then C.Ink else C.Text
	end
	local f = folder()
	local online = f ~= nil and f:GetAttribute("Online") == true
	local rows
	if tab == "server" then
		rows = serverRows()
		subtitle.Text = "Everyone in this server, all-time miles"
	else
		rows = decode(if tab == "week" then "Week" else "AllTime")
		subtitle.Text = if tab == "week"
			then "Top drivers in the world this week · " .. resetText()
			else "Top drivers in the world, all time"
		if not online then
			subtitle.Text = "World board offline, showing this server"
		end
	end
	if #rows == 0 then
		UI.label({
			Text = "Nobody on the board yet. Drive a mile and it's yours!",
			TextScaled = false,
			TextSize = S.name,
			Font = UI.BodyFont,
			TextColor3 = C.Muted,
			TextWrapped = true,
			Size = UDim2.new(1, -6, 0, S.row * 2),
			LayoutOrder = 1,
			Parent = list,
		})
	end
	for i, data in rows do
		row(i, data, i)
	end
	local total = player:GetAttribute("RoadRageMiles")
	local week = player:GetAttribute("RoadRageMilesWeek")
	footer.Text = string.format(
		"You: %s all time · %s this week · %d studs = 1 mile",
		fmt(if typeof(total) == "number" then total else 0),
		fmt(if typeof(week) == "number" then week else 0),
		MC.StudsPerMile
	)
end

local function build(parent: Instance)
	backdrop = UI.backdrop(parent, MilesBoardView.close)
	backdrop.Name = "MilesBackdrop"
	backdrop.ZIndex = 20
	local p = UI.glass({
		Name = "MilesBoard",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(S.w, S.h),
		Visible = false,
		ZIndex = 21,
		Parent = parent,
	}, AMBER)
	panel = p
	UI.padding(S.pad).Parent = p

	local title = UI.label({
		Text = "🏆 TOP DRIVERS",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = S.title,
		TextColor3 = AMBER,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, -S.tab, 0, S.title + 4),
		Parent = p,
	})
	UI.textStroke(title, 2, 0)
	local close = UI.button({ Text = "X", BackgroundColor3 = C.Steel, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.fromOffset(S.tab, S.tab) })
	close.Activated:Connect(MilesBoardView.close)
	close.Parent = p

	local tabsY = S.title + 10
	local tabs = UI.new("Frame", { BackgroundTransparency = 1, Position = UDim2.fromOffset(0, tabsY), Size = UDim2.new(1, 0, 0, S.tab), Parent = p })
	UI.list(Enum.FillDirection.Horizontal, 6).Parent = tabs
	for i, t in TABS do
		local b = UI.button({
			Text = t.label,
			TextScaled = false,
			TextSize = S.small + 1,
			BackgroundColor3 = C.Steel,
			Size = UDim2.new(1 / #TABS, -4, 1, 0),
			LayoutOrder = i,
			Parent = tabs,
		})
		b.Activated:Connect(function()
			tab = t.id
			render()
		end)
		tabButtons[t.id] = b
	end

	local subY = tabsY + S.tab + 6
	subtitle = UI.label({
		Text = "",
		TextScaled = false,
		TextSize = S.small,
		Font = UI.BodyFont,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(0, subY),
		Size = UDim2.new(1, 0, 0, S.small + 4),
		Parent = p,
	})

	local listY = subY + S.small + 10
	local footerH = S.small + 6
	list = UI.new("ScrollingFrame", {
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(0, listY),
		Size = UDim2.new(1, 0, 1, -(listY + footerH + 6)),
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 4,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Parent = p,
	})
	UI.list(Enum.FillDirection.Vertical, 4, { SortOrder = Enum.SortOrder.LayoutOrder }).Parent = list

	footer = UI.label({
		Text = "",
		TextScaled = false,
		TextSize = S.small,
		Font = UI.BodyFont,
		TextColor3 = C.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, footerH),
		Parent = p,
	})
end

function MilesBoardView.isOpen(): boolean
	return panel ~= nil and panel.Visible
end

function MilesBoardView.open(parent: Instance)
	if not MC.Enabled then
		return
	end
	if not panel then
		build(parent)
	end
	UI.openModal(panel :: Frame, backdrop)
	render()
	alive += 1
	local token = alive
	-- Live while open: the boards and everyone's totals change every few seconds. Closes itself
	-- when the lobby screen goes away (driving off, the garage), so it never redraws unseen.
	task.spawn(function()
		while alive == token and MilesBoardView.isOpen() do
			task.wait(MC.UiRefreshSeconds)
			if alive ~= token or not MilesBoardView.isOpen() then
				break
			end
			local host = panel and panel.Parent
			if host and host:IsA("GuiObject") and not host.Visible then
				MilesBoardView.close()
				break
			end
			render()
		end
	end)
end

function MilesBoardView.close()
	alive += 1
	if panel then
		UI.closeModal(panel, backdrop)
	end
end

function MilesBoardView.toggle(parent: Instance)
	if MilesBoardView.isOpen() then
		MilesBoardView.close()
	else
		MilesBoardView.open(parent)
	end
end

return MilesBoardView
