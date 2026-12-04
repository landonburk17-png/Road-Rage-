--[[
	Phone/Comments: the typed side of HonkGram, drawn for the Feed. Players' own words always look
	different from the game's: the game's caption is plain text with green hashtags; a player's
	words sit in a dark box under their name ("✏️ Jake  worth it"), never in the picture, the draft
	popup or a banner.

	What's here
	  - paintCard(card, post): under a post's picture, the author's typed caption (post.t; one line on
	    a phone, a tap shows all of it), a preview of the last comments (post.c: one line on a phone,
	    Config.Phone.Text.CommentsShown on a computer) and "💬 N comments", which opens the sheet.
	  - The comments sheet: covers the feed inside the phone. Back, the box to add a comment at the
	    TOP (a phone's keyboard covers the bottom of the screen), then every comment, oldest first.
	    Flat on purpose: no reply button, no quoting, no @mentions (Roblox's rules for comments:
	    "Don't let comments support a reply feature"). "↩️ Text" on someone else's comment opens a
	    private chat with its writer in the Texts app instead (real chat on TextChatService,
	    TextsService), so any conversation happens there, never under the comment.
	    Each comment can be removed by its writer, the post's author or anyone the post names or
	    named before untagging (the server's cm flag; PhoneAction "uncomment"),
	    hidden on this phone only (🙈), and its writer blocked through Roblox (🚫, StarterGui
	    PromptBlockPlayer). Roblox has no API that opens its report flow from a game, so the sheet
	    points to the Roblox menu's Report instead.
	  - Hidden here: comments and captions by anyone you blocked on Roblox, tuned out in the jam
	    (JamEvent "Tuned", at once; the server stops sending them too) or hid. The server already
	    sends only what this viewer may see (filtered, chat permission per pair).

	Text arrives filtered from the server and is drawn with RichText, so every name and every word is
	escaped (Feed's escape): unescaped, typed text would be markup.
]]

local Players = game:GetService("Players")
local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))
local Composer = require(script.Parent:WaitForChild("Composer"))
local SnapText = require(script.Parent:WaitForChild("SnapText"))

local Comments = {}

local player = Players.LocalPlayer
local C = UI.Colors
local TX = Config.Phone.Text
local PhoneAction = Remotes.event("PhoneAction")

local ctx = nil -- Feed's shared pieces (see Comments.init)
local tuned = {} -- [UserId] = true: tuned out in the jam (JamEvent "Tuned")
local hidden = {} -- [comment id] = true: hidden on this phone
local sheet = nil -- { frame, title, holder, reason, list, back, width }
local openId = nil -- the post whose comments are open
local composer = nil -- the sheet's comment box

--------------------------------------------------------------------------------------------------
-- What this phone shows
--------------------------------------------------------------------------------------------------

local function shut(userId: any): boolean
	return type(userId) ~= "number" or ctx.blocked[userId] == true or tuned[userId] == true
end

-- The author's typed caption, or nil (none, or its writer is shut out here).
local function typedCaption(post)
	local said = post.t
	if type(said) ~= "table" or type(said.s) ~= "string" or type(said.n) ~= "string" or shut(said.u) then
		return nil
	end
	return said
end

-- The comments this phone shows, oldest first.
function Comments.visible(post): { any }
	local list = {}
	for _, comment in (if type(post.c) == "table" then post.c else {}) do
		if type(comment) == "table" and type(comment.s) == "string" and type(comment.n) == "string" and type(comment.i) == "number" and not shut(comment.u) and not hidden[comment.i] then
			table.insert(list, comment)
		end
	end
	return list
end

-- How many comments to count on the button: the server's count, less the ones hidden here.
local function count(post): number
	local known = if type(post.c) == "table" then #post.c else 0
	local shown = #Comments.visible(post)
	local total = if type(post.cn) == "number" then post.cn else known
	return math.max(shown, total - (known - shown))
end

local function nameText(comment, post): string
	local name = ctx.escape(comment.n)
	if comment.u == player.UserId then
		name ..= " (you)"
	elseif ctx.authorId(post) == comment.u then
		name ..= " · author"
	end
	return string.format("<font color=\"%s\"><b>%s</b></font>", UI.hex(C.Accent), name)
end

local function clear(frame: Instance)
	for _, child in frame:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Under a post card
--------------------------------------------------------------------------------------------------

-- card = Feed's card: { frame, said (Frame, LayoutOrder 5), talk (Frame, LayoutOrder 7), inner }.
function Comments.paintCard(card, post)
	if not card or not card.said or not post then
		return
	end
	local compact = ctx.api.compact
	local size = if compact then 11 else 13
	clear(card.said)
	clear(card.talk)

	-- The author's own caption, in a box under their name, so it never reads as the game talking.
	-- On a 📷 snap (their own picture) it goes on the photo instead (Phone/SnapText).
	local said = typedCaption(post)
	if SnapText.isSnap(post) then
		SnapText.paint(card.holder, said and said.s)
		said = nil
	end
	card.said.Visible = said ~= nil
	if said then
		local text = string.format("<font color=\"%s\"><b>✏️ %s</b></font>  %s", UI.hex(C.Accent), ctx.escape(said.n), ctx.escape(said.s))
		local box = UI.new("TextButton", {
			Name = "Typed",
			Text = text,
			RichText = true,
			Font = UI.BodyFont,
			TextSize = size,
			TextColor3 = C.Text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			TextWrapped = not compact,
			TextTruncate = if compact then Enum.TextTruncate.AtEnd else Enum.TextTruncate.None,
			AutoButtonColor = false,
			Selectable = compact,
			BackgroundColor3 = C.Ink,
			BackgroundTransparency = 0.35,
			BorderSizePixel = 0,
			Size = UDim2.fromOffset(card.inner, if compact then size + 8 else 0),
			AutomaticSize = if compact then Enum.AutomaticSize.None else Enum.AutomaticSize.Y,
			Parent = card.said,
		}, { UI.corner(UI.Radius.S), UI.padding(4, 6) })
		if compact then
			-- One line on a phone; a tap opens all of it (and closes it again).
			box.Activated:Connect(function()
				local open = box.AutomaticSize == Enum.AutomaticSize.None
				box.TextWrapped = open
				box.TextTruncate = if open then Enum.TextTruncate.None else Enum.TextTruncate.AtEnd
				box.AutomaticSize = if open then Enum.AutomaticSize.Y else Enum.AutomaticSize.None
				box.Size = UDim2.fromOffset(card.inner, if open then 0 else size + 8)
				ctx.refreshVisible()
			end)
		end
	end

	-- The last comment or two, then the button that opens them all.
	local list = Comments.visible(post)
	local preview = if compact then 1 else TX.CommentsShown
	for index = math.max(1, #list - preview + 1), #list do
		local comment = list[index]
		UI.label({
			Name = "Comment",
			Text = nameText(comment, post) .. " " .. ctx.escape(comment.s),
			RichText = true,
			TextScaled = false,
			TextSize = size - 1,
			Font = UI.BodyFont,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			TextWrapped = not compact,
			TextTruncate = if compact then Enum.TextTruncate.AtEnd else Enum.TextTruncate.None,
			Size = UDim2.fromOffset(card.inner, if compact then size + 2 else 0),
			AutomaticSize = if compact then Enum.AutomaticSize.None else Enum.AutomaticSize.Y,
			LayoutOrder = index,
			Parent = card.talk,
		})
	end
	local total = count(post)
	if total > 0 or Composer.canType() == true then
		local label
		if total == 0 then
			label = "💬 Comment"
		elseif compact then
			label = "💬 " .. total
		else
			label = "💬 " .. total .. (if total == 1 then " comment" else " comments")
		end
		local button = UI.new("TextButton", {
			Name = "OpenComments",
			Text = label,
			Font = UI.BodyFont,
			TextSize = size - 1,
			TextColor3 = C.Good,
			TextXAlignment = Enum.TextXAlignment.Left,
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(card.inner, if compact then 14 else 16),
			LayoutOrder = 1000,
			Parent = card.talk,
		})
		local id = post.id
		button.Activated:Connect(function()
			Comments.open(id)
		end)
	end
	card.talk.Visible = #card.talk:GetChildren() > 1 -- more than its UIListLayout
end

--------------------------------------------------------------------------------------------------
-- The comments sheet
--------------------------------------------------------------------------------------------------

local function smallButton(parent: Instance, text: string, color: Color3, order: number, onTap: () -> ())
	local button = UI.new("TextButton", {
		Text = text,
		Font = UI.BodyFont,
		TextSize = if ctx.api.compact then 10 else 11,
		TextColor3 = color,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(0, 14),
		AutomaticSize = Enum.AutomaticSize.X,
		LayoutOrder = order,
		Parent = parent,
	})
	button.Activated:Connect(onTap)
	return button
end

local function block(userId: number)
	local other = Players:GetPlayerByUserId(userId)
	if other then
		-- Roblox's own block prompt; the Feed hears PlayerBlockedEvent and hides them everywhere.
		pcall(StarterGui.SetCore, StarterGui, "PromptBlockPlayer", other)
	end
end

local function renderSheet()
	if not sheet or not openId then
		return
	end
	local post = ctx.posts[openId]
	if not post then
		Comments.close()
		return
	end
	local compact = ctx.api.compact
	local size = if compact then 11 else 13
	local list = Comments.visible(post)
	sheet.title.Text = "💬 Comments" .. (if #list > 0 then " · " .. #list else "")
	clear(sheet.list)
	-- The post's author, and anyone it names (or named before untagging), may remove any comment
	-- (the server's canModerate, sent as cm).
	local mineOwn = ctx.authorId(post) == player.UserId or post.cm == true
	-- The server says why this phone can't comment here (already did, full, shut out): say so
	-- instead of offering a box it would refuse.
	local refusal = if type(post.nc) == "string" and Composer.canType() == true then post.nc else nil
	if composer then
		composer.frame.Visible = refusal == nil
	end
	sheet.reason.Visible = refusal ~= nil
	sheet.reason.Text = refusal or ""
	for order, comment in list do
		local row = UI.new("Frame", {
			Name = "Comment",
			Size = UDim2.new(1, -4, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = C.PanelLight,
			BorderSizePixel = 0,
			LayoutOrder = order,
			Parent = sheet.list,
		}, { UI.corner(UI.Radius.S), UI.padding(5), UI.list(Enum.FillDirection.Vertical, 2) })
		UI.label({
			Text = nameText(comment, post) .. " " .. ctx.escape(comment.s),
			RichText = true,
			TextScaled = false,
			TextWrapped = true,
			TextSize = size - 1,
			Font = UI.BodyFont,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 1,
			Parent = row,
		})
		local actions = UI.new("Frame", {
			Size = UDim2.new(1, 0, 0, 14),
			BackgroundTransparency = 1,
			LayoutOrder = 2,
			Parent = row,
		}, {
			-- Up to four buttons (Remove, Text, Hide, Block): a tighter gap keeps them inside the
			-- compact phone's ~200 px.
			UI.list(Enum.FillDirection.Horizontal, if ctx.api.compact then 6 else 10, { HorizontalAlignment = Enum.HorizontalAlignment.Right }),
		})
		local postId, commentId, writer = post.id, comment.i, comment.u
		if writer == player.UserId or mineOwn then
			smallButton(actions, "🗑️ Remove", C.Muted, 1, function()
				PhoneAction:FireServer("uncomment", { id = postId, cid = commentId })
			end)
		end
		if writer ~= player.UserId then
			smallButton(actions, "🙈 Hide", C.Muted, 2, function()
				hidden[commentId] = true
				ctx.api.toast("🙈 Hidden on your phone")
				ctx.repaint(postId)
			end)
			if Players:GetPlayerByUserId(writer) then
				local openTexts = ctx.api.openTexts
				if openTexts and Config.Phone.Texts.Enabled then
					smallButton(actions, PhoneCatalog.Text.textsComment, C.Blue, 0, function()
						openTexts(writer, postId)
					end)
				end
				smallButton(actions, "🚫 Block", C.Rage, 3, function()
					block(writer)
				end)
			end
		end
	end
	UI.label({
		Name = "Note",
		Text = (if #list == 0 then "No comments yet.\n" else "") .. "🚩 To report someone, open the Roblox menu and pick Report.",
		TextScaled = false,
		TextWrapped = true,
		TextSize = size - 2,
		Font = UI.LightFont,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, -4, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1e6,
		Parent = sheet.list,
	})
end

function Comments.isOpen(): boolean
	return openId ~= nil
end

function Comments.openId(): number?
	return openId
end

function Comments.open(postId: number)
	if not sheet or not ctx.posts[postId] then
		return
	end
	if composer then
		composer.destroy()
		composer = nil
	end
	openId = postId
	sheet.frame.Visible = true
	ctx.list.Visible = false
	composer = Composer.new({
		parent = sheet.holder,
		order = 1,
		width = sheet.width,
		compact = ctx.api.compact,
		max = TX.CommentMax,
		placeholder = "Add a comment",
		sendLabel = "SEND",
		onSend = function(text: string)
			if openId then
				PhoneAction:FireServer("comment", { id = openId, text = text })
			end
		end,
	})
	renderSheet()
	sheet.list.CanvasPosition = Vector2.zero
	-- Everything this phone may see (the card only had the last few).
	PhoneAction:FireServer("comments", postId)
	local selected = GuiService.SelectedObject
	if selected and selected:IsDescendantOf(ctx.screen) then
		GuiService.SelectedObject = sheet.back
	end
end

function Comments.close()
	if not openId then
		return
	end
	openId = nil
	if composer then
		composer.destroy()
		composer = nil
	end
	if sheet then
		local selected = GuiService.SelectedObject
		local wasHere = selected ~= nil and selected:IsDescendantOf(sheet.frame)
		sheet.frame.Visible = false
		ctx.list.Visible = ctx.feedTab()
		if wasHere then
			GuiService.SelectedObject = nil
		end
	end
	ctx.refreshVisible()
end

-- A post's typed side changed (PhoneEvent "said", a block, a hide): redraw the sheet if it's open.
-- The box shows or hides with the post's nc (why this phone can't comment) in renderSheet.
function Comments.refresh(postId: number)
	if openId == postId then
		renderSheet()
	end
end

-- Redraws the open sheet whatever it shows (blocks and tune outs change every post).
function Comments.refreshOpen()
	if openId then
		renderSheet()
	end
end

-- ctx = {
--   api (the shell: compact, toast), posts, blocked (Feed's tables, shared), escape,
--   authorId(post) -> UserId?, refreshVisible(), repaint(postId), repaintAll(), feedTab() -> bool,
--   screen (the Feed's app area), list (the posts ScrollingFrame), top (y under the app header),
--   width (the app area's width in design pixels)
-- }
function Comments.init(context)
	ctx = context
	local compact = ctx.api.compact
	local headerHeight = if compact then 20 else 24
	local holderHeight = if compact then 40 else 46
	local frame = UI.new("Frame", {
		Name = "CommentsSheet",
		Position = UDim2.fromOffset(0, ctx.top),
		Size = UDim2.new(1, 0, 1, -ctx.top),
		BackgroundColor3 = C.Panel,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 5,
		Parent = ctx.screen,
	}, { UI.corner(UI.Radius.S) })
	local back = UI.button({
		Name = "Back",
		Text = "‹ Back",
		TextScaled = false,
		TextSize = if compact then 11 else 13,
		BackgroundColor3 = C.Steel,
		Size = UDim2.fromOffset(if compact then 50 else 64, headerHeight),
		Parent = frame,
	})
	back.Activated:Connect(Comments.close)
	local title = UI.label({
		Name = "Title",
		Text = "💬 Comments",
		TextScaled = false,
		TextSize = if compact then 12 else 14,
		Font = UI.Font,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset((if compact then 50 else 64) + 6, 0),
		Size = UDim2.new(1, -((if compact then 50 else 64) + 6), 0, headerHeight),
		Parent = frame,
	})
	local holder = UI.new("Frame", {
		Name = "Box",
		Position = UDim2.fromOffset(0, headerHeight + 4),
		Size = UDim2.new(1, 0, 0, holderHeight),
		BackgroundTransparency = 1,
		Parent = frame,
	}, { UI.list(Enum.FillDirection.Vertical, 0) })
	local reason = UI.label({
		Name = "Reason",
		Text = "",
		TextScaled = false,
		TextWrapped = true,
		TextSize = if compact then 10 else 12,
		Font = UI.LightFont,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 2,
		Visible = false,
		Parent = holder,
	})
	local listTop = headerHeight + 4 + holderHeight + 2
	local list = UI.new("ScrollingFrame", {
		Name = "List",
		Position = UDim2.fromOffset(0, listTop),
		Size = UDim2.new(1, 0, 1, -listTop),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 3,
		ScrollBarImageColor3 = C.Muted,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Selectable = false,
		Parent = frame,
	}, { UI.list(Enum.FillDirection.Vertical, 4, { HorizontalAlignment = Enum.HorizontalAlignment.Center }) })
	sheet = { frame = frame, title = title, holder = holder, reason = reason, list = list, back = back, width = ctx.width }

	-- Tune out reaches only this phone (JamEvent "Tuned"): hide that player's words at once.
	Remotes.event("JamEvent").OnClientEvent:Connect(function(kind: any, data: any)
		if kind == "Tuned" and type(data) == "table" and type(data.userId) == "number" then
			tuned[data.userId] = if data.on then true else nil
			ctx.repaintAll()
		end
	end)
end

return Comments
