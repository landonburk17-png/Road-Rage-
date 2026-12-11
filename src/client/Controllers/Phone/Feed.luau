--[[
	Phone/Feed: HonkGram, the phone's social media app (the brief's "most important app").

	What's on screen
	  - The feed: every post in this server, newest first. A card is the author (avatar, name, "NPC"
	    for the DriverPersonalities accounts, and on computers a 📍 line for where it was taken), the
	    post's picture in the format the server picked (Phone/Formats: photo, meme, news, split,
	    honker or quote, drawn from post.look), the caption the game wrote (PhoneCatalog.render)
	    with its hashtags, the author's own typed caption if they added one, the reaction buttons
	    (❤️ 😂 💢 🤡, taps only; no 🤡 on a post that names another player), a preview of the
	    comments and "💬 N comments" (Phone/Comments). Card LayoutOrders: 1 header, 2 location
	    (computers), 3-4 picture and game caption, 5 typed caption, 6 reactions, 7 comments, 9
	    footer, 10 the caption box. Your own posts show 🗑️ Delete (and ✏️ Caption for
	    Config.Phone.Text.CaptionEditSeconds after posting); posts that tag you show 🏷️ Untag me.
	  - Typed text (captions and comments) is the only player-written text here. It's filtered and
	    checked on the server (PhoneService) and drawn by Phone/Comments apart from the game's caption,
	    under the writer's name; it never goes in the picture (Formats), the draft popup or a banner.
	    The boxes are Phone/Composer (one caption or comment a minute, server side; shown only to
	    accounts Roblox lets chat, everyone else keeps reactions).
	    The honker and quote formats draw the caption in the picture, so under them only the
	    hashtags show (Formats.captionMode).
	  - On a phone (UI.Hud.phone.compact) the picture is full width and the caption sits on a dark
	    shade over its bottom (Config.Phone.CompactShade), about two lines; tapping the picture opens
	    the whole caption under it. On a computer the caption is under the picture.
	  - Roblox blocks: posts by someone you blocked never show, anyone you blocked reads "someone",
	    notifications from them are dropped, and the server is told ("blocks") so it keeps the two of
	    you out of each other's posts.
	  - The draft: when the server offers you a moment ("📸 Post this?"), it's pinned on top with a
	    countdown, POST, ✏️ and X. ✏️ opens an optional caption box (PhoneAction "compose" gives the
	    draft Config.Phone.Text.ComposeSeconds); POST sends the caption with the draft, and the post
	    goes up at once while the caption follows once filtered (a POST while the minute's gate is
	    shut keeps the caption and says when; a second POST posts without it). While the phone is closed the shell
	    pops the same card up beside the phone button (renderPopup, no caption box), so posting is
	    one tap either way.
	  - 🔔 Activity: your notifications ("Jake 😂'd your post", "📸 Brake Checker posted about you").

	Everything comes from PhoneService through PhoneEvent and goes back as PhoneAction intents; the
	client never shows typed text it didn't get back filtered from the server. Pictures are built
	only for cards on screen, at most Config.Phone.StillsPerFrame per frame, and cleared as they
	scroll away or the phone closes (each car is ~90 parts; Formats.clear also stops the news
	ticker). The pinned draft's picture waits until the Feed is open.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))
local Formats = require(script.Parent:WaitForChild("Formats"))
local Composer = require(script.Parent:WaitForChild("Composer"))
local SnapText = require(script.Parent:WaitForChild("SnapText"))
local Comments = require(script.Parent:WaitForChild("Comments"))

local Feed = {}

local player = Players.LocalPlayer
local C = UI.Colors
local PC = Config.Phone
local PhoneAction = Remotes.event("PhoneAction")
local TX = PC.Text

local DRAFT_ORDER = -2 ^ 30 -- the pinned draft sits above every post
local STILL_RATIO = 0.56 -- still height / width (computers; phones use Config.Phone.CompactStillRatio)
local AGO_EVERY = 30 -- seconds between refreshes of the "2m" labels

local api = nil -- the shell's callbacks (see PhoneController)
local refs = {}
local posts = {} -- [id] = post data from the server
local cards = {} -- [id] = { frame, holder, still = { w, h }, built, reactions = { [id] = button }, footer }
local draft = nil -- the offered post: server data + { expiresAt, sending }
local draftCards = {} -- the draft's cards on screen (pinned in the feed, and the popup)
local draftFills = {} -- their countdown bars (re-run when "draftTime" gives the draft longer)
local draftComposer = nil -- the pinned draft's caption box (Phone/Composer), once ✏️ was tapped
local activity = {} -- { { icon, text, at } }, newest first
local unread = 0
local tab = "feed"
local shown = false
local blocked = {} -- [UserId] = true: Roblox blocks (GetBlockedUserIds, PlayerBlocked / PlayerUnblocked)
local visibleQueued = false
local stillQueue = {} -- { { holder, post, w, h, ok } }: stills waiting to be built, a few per frame
local stillPumping = false
local draftStill = nil -- the pinned draft's still, built once the Feed is open: { holder, w, h, built }
local refreshVisible -- defined below (cards ask for it when they're made, or a caption opens)

--------------------------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------------------------

-- Is the player on a gamepad right now? A pad that is only plugged in doesn't count: keyboard players
-- with a controller on the desk were told to press "POST (L1)".
local function lastInputIsGamepad(): boolean
	local last = UserInputService:GetLastInputType()
	return last.Name:sub(1, 7) == "Gamepad"
end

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

-- Posts by someone you blocked on Roblox stay off your phone.
local function hiddenForMe(post): boolean
	local author = authorOf(post)
	return author ~= nil and author.k == "p" and blocked[author.u] == true
end

-- Anyone you blocked reads "someone" in a post (the server does the same once it hears about the
-- block; this covers the moment in between). Returns true if anything changed.
local function maskBlocked(post): boolean
	local changed = false
	for index, actor in post.actors or {} do
		if type(actor) == "table" and actor.k == "p" and actor.u ~= player.UserId and blocked[actor.u] then
			post.actors[index] = { k = "x" }
			changed = true
		end
	end
	return changed
end

-- Destroys a post or draft card, first stopping what its picture runs (the news ticker, the REC
-- blink: looping tweens that would otherwise keep a destroyed picture alive).
local function destroyCard(frame: Instance)
	for _, child in frame:GetDescendants() do
		if child.Name == "Still" and child:IsA("Frame") then
			Formats.clear(child)
		end
	end
	frame:Destroy()
end

local function textSize(normal: number): number
	return if api and api.compact then normal - 2 else normal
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
	Formats.avatar(row, author, height - 2).Position = UDim2.fromOffset(0, 1)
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

-- The reactions a post offers: no 🤡 on a post that names another player.
local function reactionsFor(post): { any }
	local list = {}
	local others = PhoneCatalog.namesOtherPlayer(post)
	for _, reaction in PhoneCatalog.Reactions do
		if not (reaction.notOnOthers and others) then
			table.insert(list, reaction)
		end
	end
	return list
end

-- The caption and its hashtags as rich text. mode "tags" (the picture already shows the caption:
-- honker, quote) gives only the hashtags, or "" when there are none.
local function captionText(post, mode: string?): string
	local caption, tags = PhoneCatalog.render(post)
	local tagText = if #tags > 0 then string.format("<font color=\"%s\">%s</font>", UI.hex(C.Good), escape(table.concat(tags, " "))) else ""
	if mode == "tags" then
		return tagText
	end
	local text = escape(caption)
	if tagText ~= "" then
		text ..= " " .. tagText
	end
	return text
end

-- Computers: where the picture was taken, under the author line ("📍 Rage River Bridge").
local function locationLine(parent: Instance, post, order: number)
	local look = PhoneCatalog.resolveLook(post)
	local place = PhoneCatalog.LocationNames[look.c]
	if not place then
		return
	end
	UI.label({
		Name = "Location",
		Text = "📍 " .. place,
		TextScaled = false,
		TextSize = textSize(11),
		Font = UI.LightFont,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, 0, 0, 14),
		LayoutOrder = order,
		Parent = parent,
	})
end

-- The picture and the caption. Returns the picture's holder and its size in design pixels.
--   Computer: the picture, then the caption under it (only the hashtags in "tags" mode).
--   Phone (UI.Hud.phone.compact): the picture full width with the caption on a dark shade over its
--   bottom (about two lines; Formats keeps stickers, HUD and card text above the shade), and a tap
--   on the picture opens the whole caption under it. Uses LayoutOrders `order` and `order + 1`.
-- `draftCard` ("pinned" or "popup") is a phone's draft card: a shorter still (Config.Phone.
-- CompactDraftStillRatio), so the card fits the phone's feed and the popup ends above the revenge
-- pill, and no tap-to-expand in the popup (the whole caption would push it down onto the pill).
local function body(parent: Instance, post, order: number, innerWidth: number, draftCard: string?): (Frame, number, number)
	local compact = api.compact
	local mode = Formats.captionMode(post)
	local stillW = innerWidth
	local ratio = if not compact then STILL_RATIO elseif draftCard then PC.CompactDraftStillRatio else PC.CompactStillRatio
	local stillH = math.floor(innerWidth * ratio)
	local holder = UI.new("Frame", {
		Name = "Still",
		Size = UDim2.fromOffset(stillW, stillH),
		BackgroundColor3 = C.Ink,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		LayoutOrder = order,
		Parent = parent,
	}, { UI.corner(UI.Radius.S) })
	UI.new("Frame", { -- a placeholder until the still is built (and while it's off screen)
		Name = "Loading",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Parent = holder,
	}, {
		UI.label({ Text = (PhoneCatalog.Moments[post.kind] or { emoji = "📸" }).emoji, Size = UDim2.fromScale(0.5, 0.5), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), TextTransparency = 0.5 }),
	})

	if not compact then
		local text = captionText(post, mode)
		UI.label({
			Name = "Caption",
			Text = text,
			RichText = true,
			TextScaled = false,
			TextWrapped = true,
			TextSize = textSize(13),
			Font = UI.BodyFont,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			Size = UDim2.new(0, innerWidth, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			Visible = text ~= "",
			LayoutOrder = order + 1,
			Parent = parent,
		})
		return holder, stillW, stillH
	end

	-- Phone: the caption on a shade over the bottom of the picture. Its children sit above
	-- everything Formats draws (Format frames use the holder's ZIndex + 12).
	local shadeHeight = math.floor(stillH * PC.CompactShade)
	local size = PC.CompactCaptionSize
	local shade = UI.new("Frame", {
		Name = "Shade",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(1, 0, 0, shadeHeight),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BorderSizePixel = 0,
		ClipsDescendants = true,
		ZIndex = holder.ZIndex + 20,
		Parent = holder,
	}, {
		UI.new("UIGradient", {
			Rotation = 90,
			Transparency = NumberSequence.new(1, 0.15),
		}),
	})
	local lines = math.max(1, math.min(2, math.floor((shadeHeight - 6) / (size * 1.25))))
	UI.label({
		Name = "Caption",
		Text = captionText(post, mode),
		RichText = true,
		TextScaled = false,
		TextWrapped = true,
		TextTruncate = Enum.TextTruncate.AtEnd,
		TextSize = size,
		Font = UI.BodyFont,
		TextColor3 = C.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 6, 1, -3),
		Size = UDim2.new(1, -12, 0, math.ceil(lines * size * 1.25)),
		ClipsDescendants = true,
		ZIndex = holder.ZIndex + 21,
		Parent = shade,
	})

	if draftCard == "popup" then
		return holder, stillW, stillH
	end

	-- A tap on the picture opens (and closes) the whole caption under it.
	local full = UI.label({
		Name = "FullCaption",
		Text = captionText(post),
		RichText = true,
		TextScaled = false,
		TextWrapped = true,
		TextSize = textSize(13),
		Font = UI.BodyFont,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Size = UDim2.new(0, innerWidth, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Visible = false,
		LayoutOrder = order + 1,
		Parent = parent,
	})
	local tap = UI.new("TextButton", {
		Name = "Expand",
		Text = "",
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		Selectable = false,
		Size = UDim2.fromScale(1, 1),
		ZIndex = holder.ZIndex + 22,
		Parent = holder,
	})
	tap.Activated:Connect(function()
		full.Visible = not full.Visible
		refreshVisible() -- the cards below moved
	end)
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
		destroyCard(card.frame)
		cards[id] = nil
	end
	if Comments.openId() == id and not posts[id] then
		Comments.close()
	end
end

-- The typed side of a post changed: redraw it under the card (in place, the picture stays) and in
-- the comments sheet if that's open on it.
local function repaintSaid(id: number)
	local post, card = posts[id], cards[id]
	if post and card then
		Comments.paintCard(card, post)
		refreshVisible()
	end
	Comments.refresh(id)
end

-- PhoneEvent "said": a post's typed side for this phone: { id, t, cn, c (all this viewer may see),
-- ce (author: edit seconds left, 0 once closed), cm (may remove anyone's comment), nc (why this
-- phone can't comment) }.
local function applySaid(data)
	if type(data) ~= "table" then
		return
	end
	local post = posts[data.id]
	if not post then
		return
	end
	post.t = if type(data.t) == "table" then data.t else nil
	post.c = if type(data.c) == "table" then data.c else {}
	post.cn = if type(data.cn) == "number" then data.cn else #post.c
	post.cm = data.cm == true
	post.nc = if type(data.nc) == "string" then data.nc else nil
	post.editUntil = if type(data.ce) == "number" then os.clock() + data.ce else post.editUntil
	local card = cards[data.id]
	if card and post.editUntil then
		-- Your own post: the footer's "Add caption" / "Edit caption" follows the caption, and goes
		-- (with an open box) once the window closes early (someone untagged themselves).
		local edit = card.frame:FindFirstChild("EditCaption", true)
		if edit and post.editUntil <= os.clock() then
			edit:Destroy()
			local open = card.frame:FindFirstChild("Composer")
			if open then
				open:Destroy()
			end
		elseif edit then
			edit.Text = if post.t then "✏️ Edit caption" else "✏️ Add caption"
		end
	end
	repaintSaid(data.id)
end

-- The caption box on your own post, for the edit window (PhoneAction "caption"; empty removes it).
local function captionBox(frame: Frame, post, inner: number)
	local existing = frame:FindFirstChild("Composer")
	if existing then
		existing:Destroy()
		return
	end
	local id = post.id
	local box = Composer.new({
		parent = frame,
		order = 10,
		width = inner,
		compact = api.compact,
		max = TX.CaptionMax,
		placeholder = if post.t then "New caption (empty removes it)" else "Add a caption",
		sendLabel = "SAVE",
		allowEmpty = function()
			local current = posts[id]
			return current ~= nil and current.t ~= nil
		end,
		free = function()
			local current = posts[id]
			return current ~= nil and current.t ~= nil
		end,
		onSend = function(text: string)
			PhoneAction:FireServer("caption", { id = id, text = text })
			local holder = frame:FindFirstChild("Composer")
			if holder then
				holder:Destroy()
			end
		end,
	})
	box.focus()
	refreshVisible()
end

-- ✏️ Add / Edit caption in your own post's footer, while the edit window is open and the phone may
-- type. Also called from "textState": a card built while "can" was unknown or false gets it later.
local function addEditButton(card, post)
	local frame, footer = card.frame, card.footer
	local editLeft = if type(post.editUntil) == "number" then post.editUntil - os.clock() else 0
	if not footer or editLeft <= 0 or Composer.canType() ~= true or footer:FindFirstChild("EditCaption") then
		return
	end
	local edit = UI.new("TextButton", {
		Name = "EditCaption",
		Text = if post.t then "✏️ Edit caption" else "✏️ Add caption",
		Font = UI.BodyFont,
		TextSize = textSize(11),
		TextColor3 = C.Good,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(0, 14),
		AutomaticSize = Enum.AutomaticSize.X,
		LayoutOrder = 1,
		Parent = footer,
	})
	edit.Activated:Connect(function()
		captionBox(frame, posts[post.id] or post, card.inner)
	end)
	-- The window closes on the server; take the button (and an open box) away with it.
	task.delay(editLeft, function()
		if edit.Parent then
			edit:Destroy()
			local open = frame:FindFirstChild("Composer")
			if open then
				open:Destroy()
			end
			refreshVisible()
		end
	end)
end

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
	local card = { frame = frame, reactions = {}, built = false, inner = inner }
	card.ago = header(frame, post, 1)
	if not api.compact then
		locationLine(frame, post, 2)
	end
	card.holder, card.stillW, card.stillH = body(frame, post, 3, inner) -- orders 3 and 4

	-- Typed text (Phone/Comments draws into these): the author's caption, then the comments.
	card.said = UI.new("Frame", {
		Name = "Said",
		Size = UDim2.fromOffset(inner, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Visible = false,
		LayoutOrder = 5,
		Parent = frame,
	}, { UI.list(Enum.FillDirection.Vertical, 2) })
	card.talk = UI.new("Frame", {
		Name = "Talk",
		Size = UDim2.fromOffset(inner, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Visible = false,
		LayoutOrder = 7,
		Parent = frame,
	}, { UI.list(Enum.FillDirection.Vertical, 2) })
	Comments.paintCard(card, post)

	-- Reactions
	local rowHeight = if api.compact then 22 else 26
	local row = UI.new("Frame", {
		Name = "Reactions",
		Size = UDim2.new(1, 0, 0, rowHeight),
		BackgroundTransparency = 1,
		LayoutOrder = 6,
		Parent = frame,
	}, { UI.list(Enum.FillDirection.Horizontal, 4) })
	local offered = reactionsFor(post)
	local each = math.floor((inner - 4 * (#offered - 1)) / #offered)
	for order, reaction in offered do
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

	-- Delete (your post) or untag (a post about you), and ✏️ Caption on your post for a while.
	local mine, tagged = isMine(post), tagsMe(post)
	if mine or tagged then
		local footer = UI.new("Frame", {
			Name = "Footer",
			Size = UDim2.new(1, 0, 0, 14),
			BackgroundTransparency = 1,
			LayoutOrder = 9,
			Parent = frame,
		}, { UI.list(Enum.FillDirection.Horizontal, 12, { HorizontalAlignment = Enum.HorizontalAlignment.Right }) })
		card.footer = footer
		if mine then
			addEditButton(card, post)
		end
		local action = UI.new("TextButton", {
			Name = "Action",
			Text = if mine then "🗑️ Delete" else "🏷️ Untag me",
			Font = UI.BodyFont,
			TextSize = textSize(11),
			TextColor3 = C.Muted,
			TextXAlignment = Enum.TextXAlignment.Right,
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(0, 14),
			AutomaticSize = Enum.AutomaticSize.X,
			LayoutOrder = 2,
			Parent = footer,
		})
		local armedAt = -math.huge
		local window = PC.DeleteConfirmSeconds
		action.Activated:Connect(function()
			if mine then
				-- Two taps, so a stray tap while driving doesn't delete a post.
				if os.clock() - armedAt > window then
					armedAt = os.clock()
					action.Text = "Tap again to delete"
					action.TextColor3 = C.Rage
					task.delay(window, function()
						if action.Parent and os.clock() - armedAt >= window then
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
	if type(post) ~= "table" or type(post.id) ~= "number" or type(post.actors) ~= "table" or hiddenForMe(post) then
		return
	end
	maskBlocked(post)
	-- The caption's edit window (the server sends `ce`, seconds left, to the author only).
	post.editUntil = if type(post.ce) == "number" then os.clock() + post.ce else nil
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

-- Builds the queued stills, Config.Phone.StillsPerFrame per frame: each is a few hundred parts, and a
-- Rage Mode moment can ask for several at once.
local function pumpStills()
	if stillPumping then
		return
	end
	stillPumping = true
	task.spawn(function()
		while #stillQueue > 0 do
			local built = 0
			while built < PC.StillsPerFrame and #stillQueue > 0 do
				local job = table.remove(stillQueue, 1)
				if job.holder.Parent and job.ok() then
					local loading = job.holder:FindFirstChild("Loading")
					if loading then
						loading.Visible = false
					end
					Formats.build(job.holder, job.post, job.w, job.h, {
						compact = api.compact,
						safeBottom = if api.compact then PC.CompactShade else nil,
					})
					built += 1
				end
			end
			RunService.Heartbeat:Wait()
		end
		stillPumping = false
	end)
end

local function queueStill(holder: Frame, post, w: number, h: number, ok: () -> boolean)
	table.insert(stillQueue, { holder = holder, post = post, w = w, h = h, ok = ok })
	pumpStills()
end

-- The pinned draft's still, once the Feed is open.
local function buildDraftStill()
	local still = draftStill
	if still and not still.built and shown and tab == "feed" and draft then
		still.built = true
		local post = draft
		queueStill(still.holder, post, still.w, still.h, function()
			return draftStill == still and draft == post
		end)
	end
end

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
			card.token = (card.token or 0) + 1
			local token = card.token
			queueStill(holder, posts[id], card.stillW, card.stillH, function()
				return cards[id] == card and card.built and card.token == token
			end)
		elseif not near and card.built and (not shown or y + h < -height * 1.5 or y > height * 2.5) then
			card.built = false
			Formats.clear(holder)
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
	draftStill = nil
	draftComposer = nil -- destroyed with its card
	for _, frame in draftCards do
		destroyCard(frame)
	end
	table.clear(draftCards)
	table.clear(draftFills)
	if refs.empty then
		refs.empty.Visible = next(posts) == nil
	end
	api.draftChanged()
end

-- `typed`: the caption the box just handed over (Enter in it); otherwise whatever is in the box.
local function sendDraft(typed: string?)
	if not draft or draft.sending then
		return
	end
	local caption = typed
	if caption == nil and draftComposer and draftComposer.box.Parent then
		caption = draftComposer.text()
		-- Typed before a comment closed the one-a-minute gate: the first POST keeps it and says when,
		-- like SEND does. A second POST posts anyway (the gate can outlast the draft) and the server
		-- says the caption didn't go, so it can be added from the post.
		local closed, left = Composer.gateClosed()
		if caption ~= "" and closed and Composer.canType() == true and not draft.gateWarned then
			draft.gateWarned = true
			api.toast(string.format(PhoneCatalog.Text.textWait, math.ceil(left)))
			return
		end
		draftComposer.clear() -- what was typed doesn't stay on screen; the filtered copy comes back
	end
	draft.sending = true
	for _, frame in draftCards do
		local post = frame:FindFirstChild("Post", true)
		if post then
			post.Text = "POSTING..."
		end
	end
	if caption and caption ~= "" and Composer.canType() == true then
		PhoneAction:FireServer("post", { id = draft.id, text = caption })
	else
		PhoneAction:FireServer("post", draft.id)
	end
	local id = draft.id
	task.delay(PC.PostRetrySeconds, function()
		-- No answer (a dropped packet): let them try again.
		if draft and draft.id == id and draft.sending then
			draft.sending = false
			for _, frame in draftCards do
				local post = frame:FindFirstChild("Post", true)
				if post then
					post.Text = post:GetAttribute("Label") or "POST"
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

-- Runs a draft countdown bar from what's left of the draft to zero.
local function runCountdown(fill: Frame)
	if not draft then
		return
	end
	local remaining = math.max(0, draft.expiresAt - os.clock())
	fill.Size = UDim2.fromScale(math.clamp(remaining / math.max(draft.seconds, 1), 0, 1), 1)
	TweenService:Create(fill, TweenInfo.new(remaining, Enum.EasingStyle.Linear), { Size = UDim2.fromScale(0, 1) }):Play()
end

-- Clears the draft when it runs out, following "draftTime" if the server gave it longer.
local function scheduleExpiry(id: number)
	if not draft or draft.id ~= id then
		return
	end
	task.delay(math.max(0, draft.expiresAt - os.clock()) + 0.05, function()
		if draft and draft.id == id then
			if os.clock() >= draft.expiresAt then
				clearDraft()
			else
				scheduleExpiry(id)
			end
		end
	end)
end

-- A draft card: headline, still, caption, countdown, POST and X. Used pinned in the feed and as the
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
	frame.Destroying:Connect(UI.pulse(edge, 0, 0.6)) -- the pulse tween repeats forever otherwise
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
	-- On a phone the countdown and POST / X come right under the title, above the picture, so they
	-- are in view at once in the phone's short feed (setDraft scrolls to the card's top).
	local compact = api.compact
	-- (On a phone the picture starts at 5, so an opened caption box fits at 4, under the countdown
	-- and in view, above the picture, away from where a phone's keyboard comes up.)
	local holder, w, h = body(frame, draft, if compact then 5 else 2, inner, if popup then "popup" else "pinned")
	if popup then
		-- A frame later, so the moment itself (Rage Mode, a sabotage landing) doesn't hitch.
		local post = draft
		queueStill(holder, post, w, h, function()
			return draft == post
		end)
	else
		draftStill = { holder = holder, w = w, h = h, built = false }
		buildDraftStill()
	end

	local _, fill = UI.bar({ Name = "Countdown", Size = UDim2.new(1, 0, 0, 4), LayoutOrder = if compact then 3 else 4, Parent = frame }, C.Accent)
	runCountdown(fill)
	table.insert(draftFills, fill)

	local buttonHeight = if api.compact then 26 else 32
	local row = UI.new("Frame", {
		Name = "Buttons",
		Size = UDim2.new(1, 0, 0, buttonHeight),
		BackgroundTransparency = 1,
		LayoutOrder = if compact then 2 else 5,
		Parent = frame,
	}, { UI.list(Enum.FillDirection.Horizontal, 6) })
	-- On a gamepad the popup's buttons are out of reach, so its button posts it (PhoneController).
	local label = if popup and lastInputIsGamepad() then "POST (" .. (string.gsub(PC.GamepadKey.Name, "^Button", "")) .. ")" else "POST"
	local post = UI.button({
		Name = "Post",
		Text = if draft.sending then "POSTING..." else label,
		BackgroundColor3 = C.Cash,
		Size = UDim2.fromOffset(inner - buttonHeight - 6, buttonHeight),
		LayoutOrder = 1,
		Parent = row,
	})
	post:SetAttribute("Label", label)
	post.Activated:Connect(function()
		sendDraft()
	end)
	-- ✏️: an optional caption, only inside the open phone (never on the popup) and only for
	-- accounts Roblox lets type.
	local canCaption = not popup and Composer.canType() == true
	if canCaption then
		post.Size = UDim2.fromOffset(inner - 2 * buttonHeight - 12, buttonHeight)
		local pen = UI.button({
			Name = "Caption",
			Text = "✏️",
			TextScaled = false,
			TextSize = textSize(14),
			BackgroundColor3 = C.Steel,
			Size = UDim2.fromOffset(buttonHeight, buttonHeight),
			LayoutOrder = 2,
			Parent = row,
		})
		local snap = SnapText.isSnap(draft)
		local function openCaption(focus: boolean)
			if not draft or draft.sending or not frame.Parent then
				return
			end
			if not draftComposer or not draftComposer.box.Parent then
				-- Once per draft: the server gives it longer to type in (answers "draftTime").
				if not draft.composing then
					draft.composing = true
					PhoneAction:FireServer("compose", draft.id)
				end
				draftComposer = Composer.new({
					parent = frame,
					order = if compact then 4 else 20,
					width = inner,
					compact = compact,
					max = TX.CaptionMax,
					placeholder = if snap then "Add text to your snap (optional)" else "Add a caption (optional)",
					onSend = function(text: string)
						sendDraft(text)
					end,
				})
				if snap then
					-- A snap's words go on the photo: show them there as they're typed (this phone only;
					-- the post shows the server's filtered copy).
					local box = draftComposer.box
					box:GetPropertyChangedSignal("Text"):Connect(function()
						SnapText.paint(holder, box.Text)
					end)
				end
				refreshVisible()
			end
			if focus then
				draftComposer.focus()
			end
		end
		pen.Activated:Connect(function()
			openCaption(true)
		end)
		if snap then
			-- The 📷 Camera's own snap opens with its text box ready (never focused: a phone's
			-- keyboard only comes up on a tap).
			task.defer(openCaption, false)
		end
	end
	local close = UI.button({
		Name = "Dismiss",
		Text = "X", -- not ✕: Roblox fonts have no glyph for it
		BackgroundColor3 = C.Steel,
		Size = UDim2.fromOffset(buttonHeight, buttonHeight),
		LayoutOrder = 3,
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
		destroyCard(frame)
	end
	table.clear(draftCards)
	table.clear(draftFills)
	draftComposer = nil
	draft = data
	draft.seconds = if type(data.seconds) == "number" then data.seconds else PC.DraftSeconds
	draft.expiresAt = os.clock() + draft.seconds
	if refs.list then
		buildDraftCard(refs.list, refs.cardWidth, false)
		-- Jump to the top for it, unless they're reading further down the feed right now.
		if not shown or refs.list.CanvasPosition.Y < 40 then
			refs.list.CanvasPosition = Vector2.zero
		end
	end
	if refs.empty then
		refs.empty.Visible = false
	end
	scheduleExpiry(data.id)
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
	Comments.close()
	refs.list.Visible = which == "feed"
	refs.activity.Visible = which == "activity"
	refs.feedTab.BackgroundColor3 = if which == "feed" then C.Blue else C.Steel
	refs.bellTab.BackgroundColor3 = if which == "activity" then C.Blue else C.Steel
	if which == "activity" then
		renderActivity()
	end
	setUnread(0)
	refreshVisible()
	buildDraftStill()
end

--------------------------------------------------------------------------------------------------
-- Roblox blocks
--------------------------------------------------------------------------------------------------

-- GetCore can error until Roblox's CoreScripts have registered these, so each one is retried
-- (the same pattern as JamController and LobbyController).
local function getCoreWithRetry(name: string): any
	for _ = 1, 20 do
		local ok, value = pcall(StarterGui.GetCore, StarterGui, name)
		if ok and value ~= nil then
			return value
		end
		task.wait(2)
	end
	return nil
end

-- Tells the server the players in this server you blocked (it only takes those). Spaced at least
-- Config.Phone.BlockReportSeconds / BlockReports apart, the last change always going out, so a burst
-- of joins never trips the server's "blocks" limit and loses one.
local blocksSentAt = -math.huge
local blocksQueued = false
local function sendBlocks()
	if blocksQueued then
		return -- the queued send reads the list when it goes, so it carries this change too
	end
	local wait = blocksSentAt + PC.BlockReportSeconds / PC.BlockReports - os.clock()
	if wait > 0 then
		blocksQueued = true
		task.delay(wait, function()
			blocksQueued = false
			sendBlocks()
		end)
		return
	end
	blocksSentAt = os.clock()
	local list = {}
	for userId in blocked do
		if Players:GetPlayerByUserId(userId) then
			table.insert(list, userId)
		end
	end
	PhoneAction:FireServer("blocks", list)
end

-- The block list changed: drop the posts of anyone blocked, mask them in the rest, and tell the
-- server.
local function applyBlocks()
	for id, post in posts do
		if hiddenForMe(post) then
			posts[id] = nil
			removeCard(id)
		elseif maskBlocked(post) and refs.list then
			buildCard(post)
		elseif cards[id] then
			Comments.paintCard(cards[id], post) -- their comments go at once
		end
	end
	Comments.refreshOpen()
	refreshVisible()
	sendBlocks()
end

local function refreshBlocked()
	-- GetBlockedUserIds only covers blocked players who are in this server, so it's re-read on joins.
	local list = getCoreWithRetry("GetBlockedUserIds")
	if typeof(list) == "table" then
		for _, userId in list do
			if typeof(userId) == "number" then
				blocked[userId] = true
			end
		end
		applyBlocks()
	end
end

local function watchBlocks()
	Players.PlayerAdded:Connect(function()
		-- Roblox may not know about a joiner yet after 3 s; the second read is cheap insurance.
		task.delay(3, refreshBlocked)
		task.delay(15, refreshBlocked)
	end)
	task.spawn(refreshBlocked)
	for name, isBlock in { PlayerBlockedEvent = true, PlayerUnblockedEvent = false } do
		task.spawn(function()
			local event = getCoreWithRetry(name)
			if typeof(event) == "Instance" and event:IsA("BindableEvent") then
				event.Event:Connect(function(who)
					local userId = if typeof(who) == "Instance" and who:IsA("Player") then who.UserId elseif typeof(who) == "number" then who else nil
					if userId then
						blocked[userId] = if isBlock then true else nil
						applyBlocks()
					end
				end)
			end
		end)
	end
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

	Composer.setToast(function(text: string)
		api.toast(text)
	end)
	Comments.init({
		api = api,
		posts = posts,
		blocked = blocked,
		escape = escape,
		authorId = function(post): number?
			local author = authorOf(post)
			return if author and author.k == "p" then author.u else nil
		end,
		refreshVisible = function()
			refreshVisible()
		end,
		repaint = function(id: number)
			repaintSaid(id)
		end,
		repaintAll = function()
			for id, card in cards do
				local post = posts[id]
				if post then
					Comments.paintCard(card, post)
				end
			end
			Comments.refreshOpen()
			refreshVisible()
		end,
		feedTab = function(): boolean
			return tab == "feed"
		end,
		screen = screen,
		list = refs.list,
		top = headerHeight + 4,
		width = width,
	})

	for _, post in posts do
		buildCard(post)
	end
	refs.empty.Visible = next(posts) == nil and draft == nil

	-- "2m" labels age while you look.
	task.spawn(function()
		while true do
			task.wait(AGO_EVERY)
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
	watchBlocks()
end

function Feed.show()
	shown = true
	showTab(tab)
	buildDraftStill()
end

-- The Feed tab at the top, where the pinned draft is (a 📷 snap just came back as one).
function Feed.showDraft()
	if not refs.list then
		return
	end
	shown = true
	showTab("feed")
	refs.list.CanvasPosition = Vector2.zero
	buildDraftStill()
end

-- Posts the waiting draft (the gamepad's button while the popup shows).
function Feed.post()
	sendDraft()
end

-- Where the gamepad's selection starts when the phone opens on the Feed: the pinned draft's POST,
-- else the Feed tab.
function Feed.firstButton(): GuiObject?
	local pinned = refs.list and refs.list:FindFirstChild("Draft")
	local post = pinned and pinned:FindFirstChild("Post", true)
	return (post or refs.feedTab) :: GuiObject?
end

function Feed.hide()
	shown = false
	-- The phone closed (or left the Feed): no text box keeps the keyboard, the driving keys come back.
	Composer.releaseAll()
	-- The pinned draft's picture comes down too (a news ticker would keep running out of sight);
	-- buildDraftStill puts it back when the Feed opens again.
	local still = draftStill
	if still and still.built then
		still.built = false
		Formats.clear(still.holder)
		local loading = still.holder:FindFirstChild("Loading")
		if loading then
			loading.Visible = true
		end
	end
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
			destroyCard(child)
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
			maskBlocked(post)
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
	elseif kind == "said" then
		applySaid(data)
	elseif kind == "saids" then
		-- Several posts' typed sides at once (a new block): { list = { said, ... } }.
		if type(data.list) == "table" then
			for _, said in data.list do
				applySaid(said)
			end
		end
	elseif kind == "textState" then
		Composer.setState(data)
		-- Whether the boxes and ✏️ show at all depends on it: redraw what's on screen.
		for id, card in cards do
			local post = posts[id]
			if post then
				Comments.paintCard(card, post)
				if isMine(post) then
					addEditButton(card, post) -- built while "can" wasn't true yet: the window may still be open
				end
			end
		end
		Comments.refreshOpen()
		if draft and refs.list and not draftComposer then
			local pinned = refs.list:FindFirstChild("Draft")
			if pinned and (pinned:FindFirstChild("Caption", true) ~= nil) ~= (Composer.canType() == true) then
				-- Rebuilt with (or without) the ✏️ button; its picture is built again when shown.
				local index = table.find(draftCards, pinned)
				if index then
					table.remove(draftCards, index)
				end
				destroyCard(pinned)
				buildDraftCard(refs.list, refs.cardWidth, false)
			end
		end
		refreshVisible()
	elseif kind == "textNote" then
		if type(data.text) == "string" then
			api.toast(data.text)
		end
	elseif kind == "draftTime" then
		-- The caption box opened: the server gave the draft longer.
		if draft and draft.id == data.id and type(data.seconds) == "number" and data.seconds == data.seconds then
			draft.seconds = math.clamp(data.seconds, 0, TX.ComposeSeconds + 2)
			draft.expiresAt = os.clock() + draft.seconds
			for _, fill in draftFills do
				if fill.Parent then
					runCountdown(fill)
				end
			end
		end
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
						button.Text = button:GetAttribute("Label") or "POST"
					end
				end
			end
		end
		if type(data.text) == "string" then
			api.toast(data.text)
		end
	elseif kind == "notify" then
		if type(data.text) ~= "string" or (type(data.from) == "number" and blocked[data.from]) then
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
