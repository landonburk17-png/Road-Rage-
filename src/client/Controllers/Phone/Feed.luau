--[[
	Phone/Feed: HonkGram, the phone's social media app (the brief's "most important app").

	What's on screen
	  - The feed: every post in this server, newest first. A card is the author (avatar, name, "NPC"
	    for the DriverPersonalities accounts), the staged still (Phone/Stage), the caption the game
	    wrote (PhoneCatalog.render) with its hashtags, and four reaction buttons (❤️ 😂 💢 🤡, taps
	    only). Your own posts show 🗑️ Delete; posts that tag you show 🏷️ Untag me.
	  - The draft: when the server offers you a moment ("📸 Post this?"), it's pinned on top with a
	    countdown, POST and ✕. While the phone is closed the shell pops the same card up beside the
	    phone button (renderPopup), so posting is one tap either way.
	  - 🔔 Activity: your notifications ("Jake 😂'd your post", "📸 Brake Checker posted about you").

	Everything comes from PhoneService through PhoneEvent and goes back as PhoneAction intents; the
	client never writes text anyone else sees. Stills are built only for cards on screen and cleared
	as they scroll away or the phone closes (each car is ~90 parts).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))
local Stage = require(script.Parent:WaitForChild("Stage"))

local Feed = {}

local player = Players.LocalPlayer
local C = UI.Colors
local PC = Config.Phone
local PhoneAction = Remotes.event("PhoneAction")

local DRAFT_ORDER = -2 ^ 30 -- the pinned draft sits above every post
local STILL_RATIO = 0.56 -- still height / width (full cards)

local api = nil -- the shell's callbacks (see PhoneController)
local refs = {}
local posts = {} -- [id] = post data from the server
local cards = {} -- [id] = { frame, holder, still = { w, h }, built, reactions = { [id] = button }, footer }
local draft = nil -- the offered post: server data + { expiresAt, sending }
local draftCards = {} -- the draft's cards on screen (pinned in the feed, and the popup)
local activity = {} -- { { icon, text, at } }, newest first
local unread = 0
local tab = "feed"
local shown = false
local blocked = {} -- [UserId] = true: Roblox blocks, refreshed now and then
local visibleQueued = false

--------------------------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------------------------

local function escape(text: string): string
	text = string.gsub(text, "&", "&amp;")
	text = string.gsub(text, "<", "&lt;")
	text = string.gsub(text, ">", "&gt;")
	text = string.gsub(text, "\"", "&quot;")
	text = string.gsub(text, "'", "&apos;")
	return text
end

local function ago(at: any): string
	if type(at) ~= "number" then
		return ""
	end
	local seconds = math.max(0, workspace:GetServerTimeNow() - at)
	if seconds < 60 then
		return "now"
	elseif seconds < 3600 then
		return math.floor(seconds / 60) .. "m"
	end
	return math.floor(seconds / 3600) .. "h"
end

local function authorOf(post)
	return (post.actors or {})[(post.roles or {}).me or 1]
end

local function isMine(post): boolean
	local author = authorOf(post)
	return author ~= nil and author.k == "p" and author.u == player.UserId
end

local function tagsMe(post): boolean
	for index, actor in post.actors or {} do
		if index ~= (post.roles or {}).me and actor.k == "p" and actor.u == player.UserId then
			return true
		end
	end
	return false
end

local function refreshBlocked()
	local ok, list = pcall(function()
		return StarterGui:GetCore("GetBlockedUserIds")
	end)
	if ok and type(list) == "table" then
		blocked = {}
		for _, userId in list do
			blocked[userId] = true
		end
	end
end

-- Posts by someone you blocked on Roblox stay off your phone.
local function hiddenForMe(post): boolean
	local author = authorOf(post)
	return author ~= nil and author.k == "p" and blocked[author.u] == true
end

local function textSize(normal: number): number
	return if api and api.compact then normal - 2 else normal
end

-- The round picture next to a name: a player's headshot, an NPC's emoji, or 👤 for "someone".
local function avatar(parent: Instance, actor, size: number)
	local frame = UI.new("Frame", {
		Name = "Avatar",
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = C.Steel,
		BorderSizePixel = 0,
		Parent = parent,
	}, { UI.round() })
	if type(actor) == "table" and actor.k == "p" and type(actor.u) == "number" and actor.u > 0 then
		UI.new("ImageLabel", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=48&h=48", actor.u),
			Parent = frame,
		}, { UI.round() })
		return frame
	end
	local emoji = "👤"
	if type(actor) == "table" and actor.k == "n" then
		local personality = DriverPersonalities.ById[actor.p]
		emoji = if personality then personality.emoji else "🚗"
		frame.BackgroundColor3 = C.PanelLight
	elseif type(actor) == "table" and actor.k == "p" then
		emoji = "🙂" -- a Studio test player (no real avatar)
	end
	UI.label({ Text = emoji, Size = UDim2.fromScale(0.8, 0.8), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Parent = frame })
	return frame
end

-- The author line: name (and "you"), the NPC handle, and how long ago.
local function header(parent: Instance, post, order: number, rightText: string?)
	local height = if api.compact then 22 else 28
	local row = UI.new("Frame", {
		Name = "Header",
		Size = UDim2.new(1, 0, 0, height),
		BackgroundTransparency = 1,
		LayoutOrder = order,
		Parent = parent,
	})
	local author = authorOf(post)
	avatar(row, author, height - 2).Position = UDim2.fromOffset(0, 1)
	local name = PhoneCatalog.actorName(author)
	if author and author.k == "x" then
		name = "Someone"
	elseif isMine(post) then
		name ..= " (you)"
	end
	local sub = nil
	if author and author.k == "n" then
		local account = PhoneCatalog.Accounts[author.p]
		sub = (if account then "@" .. account.handle .. " · " else "") .. "NPC"
	end
	local left = height + 4
	UI.label({
		Name = "Name",
		Text = name,
		TextScaled = false,
		TextSize = textSize(14),
		Font = UI.Font,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(left, 0),
		Size = UDim2.new(1, -(left + 36), if sub then 0.58 else 1, 0),
		Parent = row,
	})
	if sub then
		UI.label({
			Name = "Handle",
			Text = sub,
			TextScaled = false,
			TextSize = textSize(11),
			Font = UI.LightFont,
			TextColor3 = C.Muted,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Position = UDim2.new(0, left, 0.58, 0),
			Size = UDim2.new(1, -(left + 36), 0.42, 0),
			Parent = row,
		})
	end
	return UI.label({
		Name = "Ago",
		Text = rightText or ago(post.at),
		TextScaled = false,
		TextSize = textSize(11),
		Font = UI.BodyFont,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0, 34, 1, 0),
		Parent = row,
	})
end

local function captionText(post): string
	local caption, tags = PhoneCatalog.render(post)
	local text = escape(caption)
	if #tags > 0 then
		text ..= string.format(" <font color=\"%s\">%s</font>", UI.hex(C.Good), escape(table.concat(tags, " ")))
	end
	return text
end

-- The still and the caption: stacked on a computer, side by side on a phone (UI.Hud.phone.compact).
-- Returns the still's holder and its size in design pixels.
local function body(parent: Instance, post, order: number, innerWidth: number): (Frame, number, number)
	local stillW, stillH
	local row = parent
	if api.compact then
		stillW = math.floor(innerWidth * 0.42)
		stillH = math.floor(stillW * 0.75)
		row = UI.new("Frame", {
			Name = "Body",
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			LayoutOrder = order,
			Parent = parent,
		}, { UI.list(Enum.FillDirection.Horizontal, 6) })
	else
		stillW = innerWidth
		stillH = math.floor(innerWidth * STILL_RATIO)
	end
	local holder = UI.new("Frame", {
		Name = "Still",
		Size = UDim2.fromOffset(stillW, stillH),
		BackgroundColor3 = C.Ink,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		LayoutOrder = order,
		Parent = row,
	}, { UI.corner(UI.Radius.S) })
	UI.new("Frame", { -- a placeholder until the still is built (and while it's off screen)
		Name = "Loading",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Parent = holder,
	}, {
		UI.label({ Text = (PhoneCatalog.Moments[post.kind] or { emoji = "📸" }).emoji, Size = UDim2.fromScale(0.5, 0.5), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), TextTransparency = 0.5 }),
	})
	UI.label({
		Name = "Caption",
		Text = captionText(post),
		RichText = true,
		TextScaled = false,
		TextWrapped = true,
		TextSize = textSize(13),
		Font = UI.BodyFont,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Size = UDim2.new(0, if api.compact then innerWidth - stillW - 6 else innerWidth, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = order + 1,
		Parent = row,
	})
	return holder, stillW, stillH
end

--------------------------------------------------------------------------------------------------
-- Post cards
--------------------------------------------------------------------------------------------------

local function paintReactions(card, post)
	local mineOwn = isMine(post)
	for id, button in card.reactions do
		local reaction = PhoneCatalog.ReactionById[id]
		local count = (post.r or {})[id] or 0
		button.Text = if count > 0 then reaction.emoji .. " " .. count else reaction.emoji
		local selected = post.mine == id
		button.BackgroundColor3 = if selected then C.Blue elseif mineOwn then C.Panel else C.Steel
		button.AutoButtonColor = not mineOwn
	end
end

local function react(post, reactionId: string)
	if isMine(post) then
		api.toast("You can't react to your own post 😅")
		return
	end
	-- Shown right away; the server's count replaces it a moment later.
	local before = post.mine
	local counts = table.clone(post.r or {})
	if before then
		counts[before] = math.max(0, (counts[before] or 0) - 1)
	end
	if before ~= reactionId then
		counts[reactionId] = (counts[reactionId] or 0) + 1
		post.mine = reactionId
	else
		post.mine = nil
	end
	post.r = counts
	local card = cards[post.id]
	if card then
		paintReactions(card, post)
	end
	PhoneAction:FireServer("react", { id = post.id, r = reactionId })
end

local function removeCard(id: number)
	local card = cards[id]
	if card then
		card.frame:Destroy()
		cards[id] = nil
	end
end

local refreshVisible -- defined below (cards ask for it when they're made)

local function buildCard(post)
	removeCard(post.id)
	local width = refs.cardWidth
	local inner = width - 16
	local frame = UI.new("Frame", {
		Name = "Post" .. post.id,
		Size = UDim2.fromOffset(width, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.PanelLight,
		BorderSizePixel = 0,
		LayoutOrder = -post.id,
		Parent = refs.list,
	}, { UI.corner(UI.Radius.M), UI.padding(8), UI.list(Enum.FillDirection.Vertical, 6) })
	local card = { frame = frame, reactions = {}, built = false }
	card.ago = header(frame, post, 1)
	card.holder, card.stillW, card.stillH = body(frame, post, 2, inner)

	-- Reactions
	local rowHeight = if api.compact then 22 else 26
	local row = UI.new("Frame", {
		Name = "Reactions",
		Size = UDim2.new(1, 0, 0, rowHeight),
		BackgroundTransparency = 1,
		LayoutOrder = 4,
		Parent = frame,
	}, { UI.list(Enum.FillDirection.Horizontal, 4) })
	local each = math.floor((inner - 4 * (#PhoneCatalog.Reactions - 1)) / #PhoneCatalog.Reactions)
	for order, reaction in PhoneCatalog.Reactions do
		local button = UI.button({
			Name = reaction.id,
			Text = reaction.emoji,
			TextScaled = false,
			TextSize = textSize(13),
			Size = UDim2.fromOffset(each, rowHeight),
			LayoutOrder = order,
			Parent = row,
		})
		button.Activated:Connect(function()
			react(posts[post.id] or post, reaction.id)
		end)
		card.reactions[reaction.id] = button
	end
	paintReactions(card, post)

	-- Delete (your post) or untag (a post about you)
	local mine, tagged = isMine(post), tagsMe(post)
	if mine or tagged then
		local action = UI.new("TextButton", {
			Name = "Footer",
			Text = if mine then "🗑️ Delete" else "🏷️ Untag me",
			Font = UI.BodyFont,
			TextSize = textSize(11),
			TextColor3 = C.Muted,
			TextXAlignment = Enum.TextXAlignment.Right,
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 14),
			LayoutOrder = 5,
			Parent = frame,
		})
		local armedAt = -math.huge
		action.Activated:Connect(function()
			if mine then
				-- Two taps, so a stray tap while driving doesn't delete a post.
				if os.clock() - armedAt > 3 then
					armedAt = os.clock()
					action.Text = "Tap again to delete"
					action.TextColor3 = C.Rage
					task.delay(3, function()
						if action.Parent and os.clock() - armedAt >= 3 then
							action.Text = "🗑️ Delete"
							action.TextColor3 = C.Muted
						end
					end)
					return
				end
				PhoneAction:FireServer("delete", post.id)
			else
				PhoneAction:FireServer("untag", post.id)
			end
		end)
	end
	cards[post.id] = card
	refreshVisible()
end

local function addPost(post)
	if type(post) ~= "table" or type(post.id) ~= "number" or hiddenForMe(post) then
		return
	end
	posts[post.id] = post
	if refs.list then
		buildCard(post)
	end
	-- Keep what the server keeps.
	local ids = {}
	for id in posts do
		table.insert(ids, id)
	end
	if #ids > PC.MaxPosts then
		table.sort(ids)
		for index = 1, #ids - PC.MaxPosts do
			posts[ids[index]] = nil
			removeCard(ids[index])
		end
	end
	if refs.empty then
		refs.empty.Visible = next(posts) == nil and draft == nil
	end
end

--------------------------------------------------------------------------------------------------
-- Building stills only for cards on screen
--------------------------------------------------------------------------------------------------

local function updateVisible()
	visibleQueued = false
	local list = refs.list
	if not list then
		return
	end
	local top = list.AbsolutePosition.Y
	local height = list.AbsoluteSize.Y
	for id, card in cards do
		local holder = card.holder
		local y = holder.AbsolutePosition.Y - top
		local h = holder.AbsoluteSize.Y
		local near = shown and tab == "feed" and y + h > -height * 0.5 and y < height * 1.5
		if near and not card.built and posts[id] then
			card.built = true
			local loading = holder:FindFirstChild("Loading")
			if loading then
				loading.Visible = false
			end
			Stage.build(holder, posts[id], card.stillW, card.stillH)
		elseif not near and card.built and (not shown or y + h < -height * 1.5 or y > height * 2.5) then
			card.built = false
			Stage.clear(holder)
			local loading = holder:FindFirstChild("Loading")
			if loading then
				loading.Visible = true
			end
		end
	end
end

refreshVisible = function()
	if not visibleQueued then
		visibleQueued = true
		task.defer(updateVisible)
	end
end

--------------------------------------------------------------------------------------------------
-- The draft ("📸 Post this?")
--------------------------------------------------------------------------------------------------

local function clearDraft()
	draft = nil
	for _, frame in draftCards do
		frame:Destroy()
	end
	table.clear(draftCards)
	if refs.empty then
		refs.empty.Visible = next(posts) == nil
	end
	api.draftChanged()
end

local function sendDraft()
	if not draft or draft.sending then
		return
	end
	draft.sending = true
	for _, frame in draftCards do
		local post = frame:FindFirstChild("Post", true)
		if post then
			post.Text = "POSTING..."
		end
	end
	PhoneAction:FireServer("post", draft.id)
	local id = draft.id
	task.delay(4, function()
		-- No answer (a dropped packet): let them try again.
		if draft and draft.id == id and draft.sending then
			draft.sending = false
			for _, frame in draftCards do
				local post = frame:FindFirstChild("Post", true)
				if post then
					post.Text = "POST"
				end
			end
		end
	end)
end

local function dismissDraft()
	if draft then
		PhoneAction:FireServer("dismiss", draft.id)
		clearDraft()
	end
end

-- A draft card: headline, still, caption, countdown, POST and ✕. Used pinned in the feed and as the
-- shell's popup while the phone is closed.
local function buildDraftCard(parent: Instance, width: number, popup: boolean): Frame
	local inner = width - 16
	local moment = PhoneCatalog.Moments[draft.kind] or { emoji = "📸", label = "" }
	local frame = UI.new("Frame", {
		Name = "Draft",
		Size = UDim2.fromOffset(width, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = if popup then 0.04 else 0,
		BorderSizePixel = 0,
		LayoutOrder = DRAFT_ORDER,
		Parent = parent,
	}, { UI.corner(UI.Radius.M), UI.padding(8), UI.list(Enum.FillDirection.Vertical, 6) })
	local edge = UI.stroke(C.Accent, 2, 0)
	edge.Parent = frame
	UI.pulse(edge, 0, 0.6)
	UI.label({
		Name = "Title",
		Text = "📸 Post this? · " .. moment.emoji .. " " .. moment.label,
		TextScaled = false,
		TextSize = textSize(14),
		Font = UI.Font,
		TextColor3 = C.Accent,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, 0, 0, if api.compact then 16 else 18),
		LayoutOrder = 1,
		Parent = frame,
	})
	local holder, w, h = body(frame, draft, 2, inner)
	Stage.build(holder, draft, w, h)
	local loading = holder:FindFirstChild("Loading")
	if loading then
		loading.Visible = false
	end

	local _, fill = UI.bar({ Name = "Countdown", Size = UDim2.new(1, 0, 0, 4), LayoutOrder = 4, Parent = frame }, C.Accent)
	local remaining = math.max(0, draft.expiresAt - os.clock())
	fill.Size = UDim2.fromScale(remaining / math.max(draft.seconds, 1), 1)
	TweenService:Create(fill, TweenInfo.new(remaining, Enum.EasingStyle.Linear), { Size = UDim2.fromScale(0, 1) }):Play()

	local buttonHeight = if api.compact then 26 else 32
	local row = UI.new("Frame", {
		Name = "Buttons",
		Size = UDim2.new(1, 0, 0, buttonHeight),
		BackgroundTransparency = 1,
		LayoutOrder = 5,
		Parent = frame,
	}, { UI.list(Enum.FillDirection.Horizontal, 6) })
	local post = UI.button({
		Name = "Post",
		Text = if draft.sending then "POSTING..." else "POST",
		BackgroundColor3 = C.Cash,
		Size = UDim2.fromOffset(inner - buttonHeight - 6, buttonHeight),
		LayoutOrder = 1,
		Parent = row,
	})
	post.Activated:Connect(sendDraft)
	local close = UI.button({
		Name = "Dismiss",
		Text = "✕",
		BackgroundColor3 = C.Steel,
		Size = UDim2.fromOffset(buttonHeight, buttonHeight),
		LayoutOrder = 2,
		Parent = row,
	})
	close.Activated:Connect(dismissDraft)
	table.insert(draftCards, frame)
	return frame
end

local function setDraft(data)
	if type(data) ~= "table" or type(data.id) ~= "number" then
		return
	end
	for _, frame in draftCards do
		frame:Destroy()
	end
	table.clear(draftCards)
	draft = data
	draft.seconds = if type(data.seconds) == "number" then data.seconds else PC.DraftSeconds
	draft.expiresAt = os.clock() + draft.seconds
	if refs.list then
		buildDraftCard(refs.list, refs.cardWidth, false)
		refs.list.CanvasPosition = Vector2.zero
	end
	if refs.empty then
		refs.empty.Visible = false
	end
	local id = data.id
	task.delay(draft.seconds, function()
		if draft and draft.id == id then
			clearDraft()
		end
	end)
	api.draftChanged()
end

--------------------------------------------------------------------------------------------------
-- Activity (🔔)
--------------------------------------------------------------------------------------------------

local function renderActivity()
	local list = refs.activity
	if not list then
		return
	end
	for _, child in list:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	if #activity == 0 then
		UI.label({
			Text = "Nothing yet. Post something and see who laughs. 😂",
			TextScaled = false,
			TextWrapped = true,
			TextSize = textSize(13),
			TextColor3 = C.Muted,
			Font = UI.BodyFont,
			Size = UDim2.new(1, 0, 0, 60),
			Parent = list,
		})
		return
	end
	for order, entry in activity do
		local row = UI.new("Frame", {
			Size = UDim2.new(1, -4, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = C.PanelLight,
			BorderSizePixel = 0,
			LayoutOrder = order,
			Parent = list,
		}, { UI.corner(UI.Radius.S), UI.padding(6) })
		UI.label({
			Text = entry.text,
			TextScaled = false,
			TextWrapped = true,
			TextSize = textSize(13),
			Font = UI.BodyFont,
			TextXAlignment = Enum.TextXAlignment.Left,
			Size = UDim2.new(1, -34, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			Parent = row,
		})
		UI.label({
			Text = ago(entry.at),
			TextScaled = false,
			TextSize = textSize(11),
			Font = UI.BodyFont,
			TextColor3 = C.Muted,
			TextXAlignment = Enum.TextXAlignment.Right,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.fromScale(1, 0),
			Size = UDim2.fromOffset(32, 14),
			Parent = row,
		})
	end
end

local function setUnread(count: number)
	unread = count
	if refs.bellTab then
		refs.bellTab.Text = if unread > 0 then "🔔 " .. unread else "🔔"
	end
	api.badge(unread)
end

local function showTab(which: string)
	tab = which
	refs.list.Visible = which == "feed"
	refs.activity.Visible = which == "activity"
	refs.feedTab.BackgroundColor3 = if which == "feed" then C.Blue else C.Steel
	refs.bellTab.BackgroundColor3 = if which == "activity" then C.Blue else C.Steel
	if which == "activity" then
		renderActivity()
	end
	setUnread(0)
	refreshVisible()
end

--------------------------------------------------------------------------------------------------
-- Public
--------------------------------------------------------------------------------------------------

-- Builds the app into `screen` (the phone's app area), `width` design pixels wide. `shell` is
-- PhoneController's callbacks: { compact, draftChanged(), badge(count), banner(text), toast(text) }.
function Feed.build(screen: Frame, width: number, shell)
	api = shell
	local compact = api.compact
	local headerHeight = if compact then 24 else 30
	local top = UI.new("Frame", {
		Name = "AppHeader",
		Size = UDim2.new(1, 0, 0, headerHeight),
		BackgroundTransparency = 1,
		Parent = screen,
	})
	UI.label({
		Text = "📰 HonkGram",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = if compact then 15 else 19,
		TextColor3 = C.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Position = UDim2.fromOffset(4, 0),
		Size = UDim2.new(1, -100, 1, 0),
		Parent = top,
	})
	local tabWidth = if compact then 40 else 46
	refs.feedTab = UI.button({
		Text = "Feed",
		TextScaled = false,
		TextSize = textSize(12),
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -(tabWidth + 6), 0.5, 0),
		Size = UDim2.fromOffset(tabWidth, headerHeight - 6),
		BackgroundColor3 = C.Blue,
		Parent = top,
	})
	refs.bellTab = UI.button({
		Text = "🔔",
		TextScaled = false,
		TextSize = textSize(12),
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -2, 0.5, 0),
		Size = UDim2.fromOffset(tabWidth, headerHeight - 6),
		BackgroundColor3 = C.Steel,
		Parent = top,
	})
	refs.feedTab.Activated:Connect(function()
		showTab("feed")
	end)
	refs.bellTab.Activated:Connect(function()
		showTab("activity")
	end)

	local function scroller(name: string): ScrollingFrame
		return UI.new("ScrollingFrame", {
			Name = name,
			Position = UDim2.fromOffset(0, headerHeight + 4),
			Size = UDim2.new(1, 0, 1, -(headerHeight + 4)),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollBarThickness = 3,
			ScrollBarImageColor3 = C.Muted,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			Selectable = false,
			Parent = screen,
		}, { UI.list(Enum.FillDirection.Vertical, 8, { HorizontalAlignment = Enum.HorizontalAlignment.Center }) })
	end
	refs.list = scroller("Posts")
	refs.activity = scroller("Activity")
	refs.activity.Visible = false
	refs.cardWidth = width - 8
	refs.list:GetPropertyChangedSignal("CanvasPosition"):Connect(refreshVisible)
	refs.list:GetPropertyChangedSignal("AbsoluteSize"):Connect(refreshVisible)

	refs.empty = UI.label({
		Name = "Empty",
		Text = "Nothing posted yet.\nGo get brake checked. 😈",
		TextScaled = false,
		TextWrapped = true,
		TextSize = textSize(13),
		TextColor3 = C.Muted,
		Font = UI.BodyFont,
		Size = UDim2.new(1, 0, 0, 60),
		LayoutOrder = 1e9,
		Parent = refs.list,
	})

	for _, post in posts do
		buildCard(post)
	end
	refs.empty.Visible = next(posts) == nil and draft == nil

	-- "2m" labels age while you look; Roblox blocks change now and then.
	task.spawn(function()
		while true do
			task.wait(30)
			refreshBlocked()
			if shown then
				for id, card in cards do
					local post = posts[id]
					if post then
						card.ago.Text = ago(post.at)
					end
				end
			end
		end
	end)
	refreshBlocked()
end

function Feed.show()
	shown = true
	showTab(tab)
end

function Feed.hide()
	shown = false
	refreshVisible()
end

function Feed.hasDraft(): boolean
	return draft ~= nil
end

-- Takes the popup draft card out of `holder`.
function Feed.clearPopup(holder: Frame)
	for _, child in holder:GetChildren() do
		if child.Name == "Draft" then
			local index = table.find(draftCards, child)
			if index then
				table.remove(draftCards, index)
			end
			child:Destroy()
		end
	end
end

-- The draft as a popup card in `holder` (the shell shows it beside the phone button while the
-- phone is closed). Returns false when there's no draft.
function Feed.renderPopup(holder: Frame, width: number): boolean
	Feed.clearPopup(holder)
	if not draft then
		return false
	end
	buildDraftCard(holder, width, true)
	return true
end

-- One PhoneEvent from the server.
function Feed.handle(kind: string, data: any)
	if type(data) ~= "table" then
		return
	end
	if kind == "sync" then
		for _, post in data.posts or {} do
			addPost(post)
		end
	elseif kind == "post" then
		addPost(data)
	elseif kind == "reactions" then
		local post = posts[data.id]
		if post then
			post.r = data.r
			post.mine = data.mine
			local card = cards[data.id]
			if card then
				paintReactions(card, post)
			end
		end
	elseif kind == "update" then
		local post = posts[data.id]
		if post and type(data.actors) == "table" then
			post.actors = data.actors
			if hiddenForMe(post) then
				posts[data.id] = nil
				removeCard(data.id)
			elseif refs.list then
				buildCard(post)
			end
		end
	elseif kind == "remove" then
		posts[data.id] = nil
		removeCard(data.id)
	elseif kind == "draft" then
		setDraft(data)
	elseif kind == "posted" then
		if draft and draft.id == data.draft then
			clearDraft()
			api.banner("✅ Posted to HonkGram!")
		end
	elseif kind == "notice" then
		if draft and draft.sending then
			draft.sending = false
			if data.drop then
				clearDraft() -- expired or gone on the server: nothing left to post
			else
				for _, frame in draftCards do
					local button = frame:FindFirstChild("Post", true)
					if button then
						button.Text = "POST"
					end
				end
			end
		end
		if type(data.text) == "string" then
			api.toast(data.text)
		end
	elseif kind == "notify" then
		if type(data.text) ~= "string" then
			return
		end
		table.insert(activity, 1, { text = data.text, at = workspace:GetServerTimeNow() })
		while #activity > PC.ActivityKept do
			table.remove(activity)
		end
		if shown and tab == "activity" then
			renderActivity()
		else
			setUnread(unread + 1)
		end
		if not shown then
			api.banner(data.text)
		end
	end
end

return Feed
