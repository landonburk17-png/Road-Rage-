--[[
	Phone/Texts: the Texts app's screens. Private chats with players you've met, as real chat on
	TextChatService (server: Services/TextsService; numbers: Config.Phone.Texts; brief:
	docs/PHONE_AND_FIRST_PERSON.md, "Texts").

	Why it doesn't draw messages: Roblox counts phones and messaging UIs as chat, and with
	platform-integrated chat (on for every game from 2027) game code can't read message text or
	draw it in its own UI. So this module draws only the frame around a chat: the contact list,
	unread counts, a header and notices, all names and game strings. Each open chat is one
	TextChannelWindow (Roblox renders the messages and its own input bar) with Target = that pair's
	private TextChannel; this module only shows and hides windows. Nothing here reads
	TextChatMessage.Text, calls SendAsync or keeps what anyone typed. If this device can't make a
	TextChannelWindow, the chat is still real: it shows in Roblox's own chat window, and the phone
	says so.

	What's here
	  - The contact list (PhoneAction "textsList", asked when the app shows and every
	    ListRefreshSeconds while it does): name, whether Roblox lets you text them, an unread count.
	    Tap a row: PhoneAction "textsOpen" UserId; the server checks Roblox's permissions, makes the
	    channel and answers "open" (or "refused" with the reason, shown as a toast).
	  - The chat view: ‹ Back, the name, 🚫 Block (Roblox's block prompt), the window, and a note
	    pointing to Roblox's Report. While it's open on a keyboard device, W A S D and the arrows go
	    to Composer's typing guard (Composer.holdDriving), because the window's input bar is Roblox's
	    and its focus can't be watched: a held driving key can't stay stuck while you type.
	  - Unread counts and "💬 Jake texted you" (a name, never the words) come from
	    TextChatService.MessageReceived: only who sent it and in which channel.
	  - Players who can't chat see why (chat off for the account, or Texts off in this game) and keep
	    everything else on the phone.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local TextChatService = game:GetService("TextChatService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))
local Composer = require(script.Parent:WaitForChild("Composer"))

local Texts = {}

local player = Players.LocalPlayer
local C = UI.Colors
local TS = Config.Phone.Texts
local Text = PhoneCatalog.Text
local PhoneAction = Remotes.event("PhoneAction")
local FOLDER_NAME = "RoadRageTexts" -- TextsService's folder under TextChatService
local CHANNEL_PATTERN = "^RRText_(%-?%d+)_(%-?%d+)$"
local HOLD_NAME = "Texts" -- our name in Composer.holdDriving
local LIST_MIN_GAP = 1 -- seconds between two list requests from here (the server limits too)

local api = nil -- the shell's callbacks (see Texts.build)
local refs = {}
local me = nil :: string? -- "ok", "no", "wait" or "off", from the server's last list
local contacts = {} -- { { u, n, s } }, as the server last listed them
local threads = {} -- [UserId] = { name, ch, live, unread, window }
local byChannel = {} -- [channel name] = UserId
local shown = false
local showToken = 0
local current: number? = nil -- the chat on screen (also kept while the phone is closed)
local pending = nil -- { u, at } while "Opening..."
local canWindow = true -- false once this device couldn't make a TextChannelWindow
local listAskedAt = -math.huge
local barTarget = nil :: TextChannel? -- the chat Roblox's chat bar points at for us (fallback only)
local barSaved = nil :: TextChannel? -- where it pointed before

--------------------------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------------------------

local function record(userId: number, name: string)
	local rec = threads[userId]
	if not rec then
		rec = { name = name, ch = nil, live = false, unread = 0, window = nil }
		threads[userId] = rec
	elseif name ~= "" then
		rec.name = name
	end
	return rec
end

local function refreshBadge()
	local total = 0
	for _, rec in threads do
		total += rec.unread
	end
	api.badge(total)
end

local function contactOf(userId: number)
	for _, entry in contacts do
		if entry.u == userId then
			return entry
		end
	end
	return nil
end

local function holdKeys(on: boolean)
	Composer.holdDriving(HOLD_NAME, on and TS.HoldKeysInChat and UserInputService.KeyboardEnabled)
end

-- Fallback only (no TextChannelWindow on this device): while a chat is on screen in the open
-- phone, Roblox's own chat bar sends to that chat, so a reply typed there can't land in the public
-- channel by mistake. Pointed back where it was as soon as the chat leaves the screen.
local function pointChatBar(channel: TextChannel?)
	local config = TextChatService:FindFirstChildOfClass("ChatInputBarConfiguration")
	if not config or channel == barTarget then
		return
	end
	pcall(function()
		if channel then
			if barTarget == nil then
				barSaved = config.TargetTextChannel
			end
			config.TargetTextChannel = channel
			barTarget = channel
		else
			if config.TargetTextChannel == barTarget or config.TargetTextChannel == nil then
				local back = barSaved
				if not back or not back.Parent then
					local defaults = TextChatService:FindFirstChild("TextChannels")
					back = defaults and defaults:FindFirstChild("RBXGeneral") :: TextChannel?
				end
				config.TargetTextChannel = back
			end
			barTarget, barSaved = nil, nil
		end
	end)
end

-- Lets go of the chat window's input bar if it has focus (the chat left the screen), so typing
-- doesn't carry on into a hidden box. The bar is Roblox's: if it isn't reachable, nothing happens.
local function releaseWindowFocus()
	pcall(function()
		local focused = UserInputService:GetFocusedTextBox()
		if not focused then
			return
		end
		for _, rec in threads do
			if rec.window and focused:IsDescendantOf(rec.window) then
				focused:ReleaseFocus(false)
				return
			end
		end
	end)
end

local function askList()
	if os.clock() - listAskedAt < LIST_MIN_GAP then
		return
	end
	listAskedAt = os.clock()
	PhoneAction:FireServer("textsList")
end

local function dropWindow(rec)
	if rec.window then
		rec.window:Destroy()
		rec.window = nil
	end
end

-- The TextChannelWindow for one chat (made once, then shown and hidden). nil if this device can't
-- make one: the chat then shows in Roblox's chat window instead.
local function windowFor(rec): GuiObject?
	if rec.window and rec.window.Parent then
		return rec.window
	end
	if not canWindow or not rec.ch then
		return nil
	end
	local ok, window = pcall(Instance.new, "TextChannelWindow")
	if not ok or typeof(window) ~= "Instance" or not window:IsA("GuiObject") then
		canWindow = false
		return nil
	end
	window.Name = "Chat"
	window.Size = UDim2.fromScale(1, 1)
	window.Visible = false
	pcall(function()
		window.BackgroundColor3 = C.Ink
	end)
	UI.corner(UI.Radius.S).Parent = window -- one of the few children a TextChannelWindow accepts
	window.Parent = refs.holder
	rec.window = window
	local ch = rec.ch
	task.spawn(function()
		-- The server made the channel before it answered; it may still be replicating.
		local holder = TextChatService:WaitForChild(FOLDER_NAME, TS.OpenWait)
		local channel = holder and holder:WaitForChild(ch, TS.OpenWait)
		if rec.window ~= window or rec.ch ~= ch then
			return -- replaced or closed meanwhile
		end
		if channel then
			pcall(function()
				window.Target = channel
			end)
		else
			-- Never arrived: an empty window would look like a dead chat. Drop it (the next tap
			-- makes a fresh one) and say so.
			dropWindow(rec)
			if current ~= nil and threads[current] == rec then
				Texts.back()
				api.toast(Text.textsTimeout)
			end
		end
	end)
	return window
end

-- A chat the server says we're in (its channel's name).
local function learn(userId: number, name: string, ch: string)
	local rec = record(userId, name)
	if rec.ch ~= ch then
		if rec.ch then
			byChannel[rec.ch] = nil
		end
		dropWindow(rec)
		rec.ch = ch
	end
	byChannel[ch] = userId
	rec.live = true
	return rec
end

--------------------------------------------------------------------------------------------------
-- Painting
--------------------------------------------------------------------------------------------------

local function statusText(entry, rec): string
	if pending and pending.u == entry.u then
		return Text.textsOpening
	end
	if rec and rec.live then
		return Text.textsStatusOpen
	end
	if entry.s == "ok" then
		return Text.textsStatusTap
	elseif entry.s == "garage" then
		return Text.textsStatusGarage
	elseif entry.s == "no" then
		return Text.textsStatusNo
	end
	return Text.textsStatusWait
end

local function paintList()
	if not refs.list then
		return
	end
	for _, child in refs.list:GetChildren() do
		if child.Name == "Contact" then
			child:Destroy()
		end
	end
	local notice = if me == "off" then Text.textsNoChat
		elseif me == "no" then Text.textsChatOff
		elseif #contacts == 0 then Text.textsEmpty
		else nil
	refs.notice.Text = notice or ""
	refs.notice.Visible = notice ~= nil
	local compact = api.compact
	local rowHeight = if compact then 26 else 34
	for order, entry in contacts do
		local rec = threads[entry.u]
		local row = UI.button({
			Name = "Contact",
			Text = "",
			BackgroundColor3 = C.PanelLight,
			Size = UDim2.new(1, -4, 0, rowHeight),
			LayoutOrder = order,
			Parent = refs.list,
		})
		UI.label({
			Text = entry.n,
			TextScaled = false,
			TextSize = if compact then 11 else 13,
			Font = UI.Font,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Position = UDim2.fromOffset(8, 2),
			Size = UDim2.new(1, -40, 0.55, 0),
			Parent = row,
		})
		UI.label({
			Text = statusText(entry, rec),
			TextScaled = false,
			TextSize = if compact then 9 else 11,
			Font = UI.LightFont,
			TextColor3 = if entry.s == "ok" or (rec and rec.live) then C.Good else C.Muted,
			TextXAlignment = Enum.TextXAlignment.Left,
			Position = UDim2.new(0, 8, 0.55, 0),
			Size = UDim2.new(1, -40, 0.45, -2),
			Parent = row,
		})
		if rec and rec.unread > 0 then
			UI.chip({
				Text = tostring(math.min(rec.unread, 99)),
				BackgroundColor3 = C.Rage,
				BackgroundTransparency = 0,
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -6, 0.5, 0),
				TextSize = if compact then 9 else 11,
				Size = UDim2.fromOffset(0, if compact then 14 else 18),
				Parent = row,
			})
		end
		local userId = entry.u
		row.Activated:Connect(function()
			Texts.openWith(userId)
		end)
	end
end

local function paintThread()
	local rec = current and threads[current]
	for userId, other in threads do
		if other.window then
			other.window.Visible = shown and userId == current
		end
	end
	if not rec then
		pointChatBar(nil)
		return
	end
	refs.title.Text = rec.name
	local window = windowFor(rec)
	if window then
		window.Visible = shown
	end
	local fallbackChannel = nil
	if window == nil and shown and rec.live and rec.ch then
		local holder = TextChatService:FindFirstChild(FOLDER_NAME)
		local found = holder and holder:FindFirstChild(rec.ch)
		fallbackChannel = if found and found:IsA("TextChannel") then found else nil
	end
	pointChatBar(fallbackChannel)
	refs.fallback.Visible = window == nil
	refs.fallback.Text = string.format(Text.textsInChat, rec.name)
	local keys = TS.HoldKeysInChat and UserInputService.KeyboardEnabled
	refs.note.Text = (if keys then Text.textsKeys .. "\n" else "") .. Text.textsReport
end

local function showThread(userId: number)
	local rec = threads[userId]
	if not rec then
		return
	end
	current = userId
	rec.unread = 0
	refreshBadge()
	refs.listView.Visible = false
	refs.threadView.Visible = true
	paintThread()
	holdKeys(shown)
end

local function backToList()
	current = nil
	releaseWindowFocus()
	holdKeys(false)
	refs.threadView.Visible = false
	refs.listView.Visible = true
	paintThread()
	paintList()
	if shown then
		askList()
	end
end

-- We're no longer in that chat ("left" / "closed", or the server's list says so).
local function forget(userId: number, rec)
	rec.live = false
	rec.unread = 0
	if rec.ch then
		byChannel[rec.ch] = nil
		rec.ch = nil
	end
	dropWindow(rec)
	refreshBadge()
	if current == userId then
		backToList()
		api.toast(Text.textsClosed)
	end
end

--------------------------------------------------------------------------------------------------
-- Messages (who and where only, never the words)
--------------------------------------------------------------------------------------------------

local function onMessage(message: TextChatMessage)
	local channel = message.TextChannel
	local source = message.TextSource
	if not channel or not source or source.UserId == player.UserId then
		return
	end
	local userId = byChannel[channel.Name]
	if not userId then
		-- A chat whose "joined" hasn't arrived yet: the channel's name says who it's with.
		local parent = channel.Parent
		local low, high = string.match(channel.Name, CHANNEL_PATTERN)
		if not low or not parent or parent.Name ~= FOLDER_NAME then
			return
		end
		local a, b = tonumber(low), tonumber(high)
		userId = if a == player.UserId then b elseif b == player.UserId then a else nil
		if not userId then
			return
		end
		local other = Players:GetPlayerByUserId(userId)
		learn(userId, if other then other.DisplayName else PhoneCatalog.Someone, channel.Name)
	end
	if source.UserId ~= userId or (shown and current == userId) then
		return
	end
	local rec = threads[userId]
	rec.unread += 1
	refreshBadge()
	paintList()
	if rec.unread == 1 then
		api.banner(string.format(Text.textsFromYou, rec.name)) -- once per unread run, not per message
	end
end

--------------------------------------------------------------------------------------------------
-- Public
--------------------------------------------------------------------------------------------------

-- Opens a chat with this player: at once if it's already open here, else through the server.
-- `postId`: from a comment's "↩️ Text" (the server counts that comment as meeting its writer).
function Texts.openWith(userId: number, postId: number?)
	if me == "off" then
		api.toast(Text.textsNoChat)
		return
	end
	if me == "no" then
		api.toast(Text.textsChatOff)
		return
	end
	local rec = threads[userId]
	if rec and rec.live and rec.ch then
		showThread(userId)
		return
	end
	if pending and pending.u == userId then
		return -- already opening: the server's answer covers this tap
	end
	local entry = postId == nil and contactOf(userId) or nil
	if entry and entry.s == "no" then
		api.toast(Text.textsCant)
		return
	elseif entry and entry.s == "garage" then
		api.toast(Text.textsGarage)
		return
	end
	local at = os.clock()
	pending = { u = userId, at = at }
	paintList()
	PhoneAction:FireServer("textsOpen", if postId then { u = userId, post = postId } else userId)
	task.delay(TS.OpenWait, function()
		if pending and pending.at == at then
			pending = nil
			api.toast(Text.textsTimeout)
			paintList()
		end
	end)
end

-- PhoneEvent "texts" (see TextsService for the shapes).
function Texts.handle(data: any)
	if type(data) ~= "table" or type(data.k) ~= "string" then
		return
	end
	local k = data.k
	if k == "list" then
		if type(data.me) == "string" then
			me = data.me
		end
		contacts = {}
		if type(data.list) == "table" then
			for _, entry in data.list do
				if type(entry) == "table" and type(entry.u) == "number" and type(entry.n) == "string" then
					table.insert(contacts, { u = entry.u, n = entry.n, s = if type(entry.s) == "string" then entry.s else "wait" })
					if type(entry.ch) == "string" then
						learn(entry.u, entry.n, entry.ch)
					else
						-- The server's list is in order with "open" / "left" / "closed" (one remote):
						-- no channel here means we're not in one with them, whatever we last heard.
						local rec = record(entry.u, entry.n)
						if rec.live and not (pending and pending.u == entry.u) then
							forget(entry.u, rec)
						end
					end
				end
			end
		end
		paintList()
	elseif k == "open" or k == "joined" then
		if type(data.u) ~= "number" or type(data.ch) ~= "string" then
			return
		end
		local name = if type(data.n) == "string" then data.n else PhoneCatalog.Someone
		learn(data.u, name, data.ch)
		if not contactOf(data.u) then
			-- A row to open it from until the next list (which always lists our chats).
			table.insert(contacts, 1, { u = data.u, n = name, s = "ok" })
		end
		if k == "open" and pending and pending.u == data.u then
			pending = nil
			if shown then
				showThread(data.u)
			end
		end
		paintList()
	elseif k == "refused" then
		if pending and pending.u == data.u then
			pending = nil
		end
		if type(data.text) == "string" then
			api.toast(data.text)
		end
		paintList()
	elseif k == "left" or k == "closed" then
		local rec = if type(data.u) == "number" then threads[data.u] else nil
		if rec then
			forget(data.u, rec)
		end
		paintList()
	end
end

-- The app came on screen.
function Texts.show()
	shown = true
	showToken += 1
	local token = showToken
	askList()
	if current and threads[current] and threads[current].live then
		showThread(current)
	else
		backToList()
	end
	task.spawn(function()
		while shown and token == showToken do
			task.wait(TS.ListRefreshSeconds)
			if shown and token == showToken and current == nil then
				askList()
			end
		end
	end)
end

-- The app went off screen (another app, home, or the phone closed): the driving keys come back.
function Texts.hide()
	shown = false
	showToken += 1
	releaseWindowFocus()
	holdKeys(false)
	paintThread()
end

-- Back to the contact list (also when an open chat's channel never arrived).
function Texts.back()
	backToList()
end

-- shell = { compact, badge(count), banner(text), toast(text) }
function Texts.build(screen: Frame, width: number, shell)
	api = shell
	local compact = shell.compact
	local headerHeight = if compact then 20 else 24
	local backWidth = if compact then 50 else 64

	-- The contact list
	local listView = UI.new("Frame", { Name = "List", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = screen })
	UI.label({
		Name = "Title",
		Text = Text.textsTitle,
		TextScaled = false,
		TextSize = if compact then 12 else 15,
		Font = UI.Font,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, 0, 0, headerHeight),
		Parent = listView,
	})
	local list = UI.new("ScrollingFrame", {
		Name = "Contacts",
		Position = UDim2.fromOffset(0, headerHeight + 2),
		Size = UDim2.new(1, 0, 1, -(headerHeight + 2)),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 3,
		ScrollBarImageColor3 = C.Muted,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Selectable = false,
		Parent = listView,
	}, { UI.list(Enum.FillDirection.Vertical, 4, { HorizontalAlignment = Enum.HorizontalAlignment.Center }) })
	refs.notice = UI.label({
		Name = "Notice",
		Text = "",
		TextScaled = false,
		TextWrapped = true,
		TextSize = if compact then 10 else 12,
		Font = UI.BodyFont,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, -4, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 0,
		Visible = false,
		Parent = list,
	})

	-- One chat
	local threadView = UI.new("Frame", { Name = "Chat", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, Parent = screen })
	local back = UI.button({
		Name = "Back",
		Text = "‹ Back",
		TextScaled = false,
		TextSize = if compact then 11 else 13,
		BackgroundColor3 = C.Steel,
		Size = UDim2.fromOffset(backWidth, headerHeight),
		Parent = threadView,
	})
	back.Activated:Connect(backToList)
	local blockWidth = if compact then 50 else 62
	refs.title = UI.label({
		Name = "Title",
		Text = "",
		TextScaled = false,
		TextSize = if compact then 12 else 14,
		Font = UI.Font,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(backWidth + 6, 0),
		Size = UDim2.new(1, -(backWidth + 6 + blockWidth), 0, headerHeight),
		Parent = threadView,
	})
	local blockButton = UI.new("TextButton", {
		Name = "Block",
		Text = Text.textsBlock,
		Font = UI.BodyFont,
		TextSize = if compact then 10 else 11,
		TextColor3 = C.Rage,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(blockWidth, headerHeight),
		Parent = threadView,
	})
	blockButton.Activated:Connect(function()
		local other = current and Players:GetPlayerByUserId(current)
		if other then
			-- Roblox's own block prompt. The Feed reports the block to the server, which then takes
			-- you out of this chat (and Roblox stops delivering between you anyway).
			pcall(StarterGui.SetCore, StarterGui, "PromptBlockPlayer", other)
		end
	end)
	local noteHeight = if compact then 22 else 30
	refs.holder = UI.new("Frame", {
		Name = "Window",
		Position = UDim2.fromOffset(0, headerHeight + 4),
		Size = UDim2.new(1, 0, 1, -(headerHeight + 4 + noteHeight)),
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.3,
		BorderSizePixel = 0,
		Parent = threadView,
	}, { UI.corner(UI.Radius.S) })
	refs.fallback = UI.label({
		Name = "InRobloxChat",
		Text = "",
		TextScaled = false,
		TextWrapped = true,
		TextSize = if compact then 10 else 12,
		Font = UI.BodyFont,
		TextColor3 = C.Text,
		Size = UDim2.new(1, -12, 1, -12),
		Position = UDim2.fromOffset(6, 6),
		Visible = false,
		Parent = refs.holder,
	})
	refs.note = UI.label({
		Name = "Note",
		Text = "",
		TextScaled = false,
		TextWrapped = true,
		TextSize = if compact then 8 else 10,
		Font = UI.LightFont,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, noteHeight),
		Parent = threadView,
	})
	UI.new("UISizeConstraint", { MaxSize = Vector2.new(width, math.huge), Parent = refs.note })

	refs.listView, refs.threadView, refs.list = listView, threadView, list

	TextChatService.MessageReceived:Connect(onMessage)
	Players.PlayerRemoving:Connect(function(other: Player)
		local rec = threads[other.UserId]
		if rec then
			dropWindow(rec)
			if rec.ch then
				byChannel[rec.ch] = nil
			end
			threads[other.UserId] = nil
			if current == other.UserId then
				backToList()
			end
			refreshBadge()
		end
	end)
	paintList()
end

return Texts
