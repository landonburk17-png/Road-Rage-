--[[
	Phone/Formats: how a HonkGram post is laid out (docs/PHONE_AND_FIRST_PERSON.md, "Looks"). The
	server picks a format per post (post.look.f, PhoneService.pickLook) and every phone draws it
	here, so a feed of the same moments still reads as a mix of photos, memes, news flashes and
	posts from the NPCs' own "Honker" accounts:
	  photo   the staged still (Phone/Stage) with its set, props, filter, weather, HUD, stickers
	          and sound-word burst
	  meme    the still without stickers, with impact-style text top and bottom
	  news    the still dressed as a breaking-news broadcast: tab, LIVE, headline, location strip
	          and a scrolling ticker of traffic news
	  split   EXPECTATION (a drawn sunny empty road) beside REALITY (the still)
	  honker  a text post card from the NPC's account: avatar, handle, the caption, counts
	  quote   the caption as an inspirational quote card on the NPC's colour

	Everything the format adds goes in one Frame named "Format" in the holder (the still itself is
	Stage's "StageRoot"), and Formats.clear takes both out and cancels the looping tweens (the news
	ticker) through Stage.track / Stage.clear.

	Picture text (memes, headlines, the ticker) is shown to everyone, so it never names a player:
	PhoneCatalog.check() keeps {me} / {them} out of it. Names only reach the honker and quote cards
	through the post's own caption (PhoneCatalog.render), which the server already masked for this
	viewer. Every choice is made from post.look, post.seed and post.at (PhoneCatalog.roll, never
	Random), so every phone draws the same post the same way. Text uses only ASCII, emoji, "·" and
	"—": Roblox fonts have no curly quotes or bullets.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))
local Stage = require(script.Parent:WaitForChild("Stage"))

local Formats = {}

local PC = Config.Phone
local C = UI.Colors
local rgb = Color3.fromRGB
local roll = PhoneCatalog.roll
local DESIGN_WIDTH = 220 -- text sizes below are for a still this wide
local WHITE = Color3.new(1, 1, 1)
local BLACK = Color3.new(0, 0, 0)
local INK = rgb(24, 26, 34)
local FORMAT_Z = 12 -- above everything Stage draws in StageRoot (it uses up to +11)
local warned = {} -- [message] = true: each build failure is reported once

-- Salts for PhoneCatalog.roll, one per choice, so the choices don't move together.
local SALT = {
	meme = 11,
	ticker = 12,
	splitShot = 13,
	headline = 14,
	expect = 15,
	rehonks = 30,
	likes = 31,
	quoteAngle = 32,
	paint = 33,
	device = 34,
}

--------------------------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------------------------

local function seedOf(post): number
	local seed = type(post) == "table" and post.seed
	if type(seed) == "number" and seed == seed then
		return math.floor(seed)
	end
	return 1
end

local function authorOf(post)
	return (post.actors or {})[(post.roles or {}).me or 1]
end

-- The NPC personality a card is about: the author when it's an NPC account, else the post's NPC.
local function personalityOf(post): (string?, any)
	local author = authorOf(post)
	-- npcFace knows the drivers and the city accounts (which have no DriverPersonalities entry).
	local actor = if type(author) == "table" and author.k == "n" then author else { k = "n", p = PhoneCatalog.captionKey(post) }
	local personality = PhoneCatalog.npcFace(actor)
	return (if personality then actor.p else nil), personality
end

local function newFrame(parent: Instance, props: { [string]: any }): Frame
	local frame = Instance.new("Frame")
	frame.BorderSizePixel = 0
	frame.BackgroundColor3 = BLACK
	for key, value in props do
		(frame :: any)[key] = value
	end
	frame.Parent = parent
	return frame
end

-- A scaled label whose largest text size follows the still's width (`base` is the size at 220 px).
local function newText(parent: Instance, w: number, base: number, props: { [string]: any }): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.TextScaled = true
	label.TextWrapped = true
	label.TextColor3 = WHITE
	label.Font = Enum.Font.BuilderSansExtraBold
	for key, value in props do
		(label :: any)[key] = value
	end
	local constraint = Instance.new("UITextSizeConstraint")
	constraint.MaxTextSize = math.max(7, math.floor(base * w / DESIGN_WIDTH))
	constraint.MinTextSize = 7
	constraint.Parent = label
	label.Parent = parent
	return label
end

local function outline(label: TextLabel, color: Color3, thickness: number, transparency: number?)
	local stroke = Instance.new("UIStroke")
	stroke.Color = color
	stroke.Thickness = thickness
	stroke.Transparency = transparency or 0
	stroke.LineJoinMode = Enum.LineJoinMode.Round
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
	stroke.Parent = label
end

local function corner(parent: Instance, scale: number, offset: number?)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(scale, offset or 0)
	c.Parent = parent
end

local function gradient(parent: Instance, top: Color3, bottom: Color3, rotation: number?)
	local g = Instance.new("UIGradient")
	g.Color = ColorSequence.new(top, bottom)
	g.Rotation = rotation or 90
	g.Parent = parent
end

-- The "Format" frame: covers the holder, above the still.
local function formatFrame(holder: Frame, opaque: boolean): Frame
	local frame = newFrame(holder, {
		Name = "Format",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ClipsDescendants = true,
		ZIndex = holder.ZIndex + FORMAT_Z,
	})
	if opaque then
		local holderCorner = holder:FindFirstChildOfClass("UICorner")
		if holderCorner then
			holderCorner:Clone().Parent = frame
		end
	end
	return frame
end

-- "1,234"
local function commas(n: number): string
	local text = tostring(math.floor(n))
	local result = string.reverse((string.gsub(string.reverse(text), "(%d%d%d)", "%1,")))
	return (string.gsub(result, "^,", ""))
end

-- Clock hours when the post was made (WorldClock), or a seeded daytime hour if the clock isn't
-- known on this phone yet. The same fallback Phone/Overlays uses, so a post's times agree.
local function hoursOf(post, seed: number): number
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	local epoch = world and world:GetAttribute("ClockEpoch")
	if typeof(epoch) == "number" and type(post.at) == "number" then
		local hours = WorldClock.at(post.at, epoch)
		return hours
	end
	return 7 + (roll(seed, 25, 12) - 1)
end

-- "7:05 AM"
local function clockText(post, seed: number): string
	local hours = hoursOf(post, seed)
	local h = math.floor(hours) % 24
	local m = math.floor((hours % 1) * 60)
	local h12 = h % 12
	if h12 == 0 then
		h12 = 12
	end
	return string.format("%d:%02d %s", h12, m, if h < 12 then "AM" else "PM")
end

local function locationOf(look): string
	return PhoneCatalog.LocationNames[look.c] or PhoneCatalog.LocationNames.open or ""
end

-- The still's own options, with what this format needs laid over them.
local function stageOpts(opts, extra: { [string]: any }?): { [string]: any }
	local result = {
		compact = opts.compact == true,
		safeBottom = opts.safeBottom,
	}
	for key, value in extra or {} do
		result[key] = value
	end
	return result
end

--------------------------------------------------------------------------------------------------
-- Avatars (the Feed's author line and the honker card)
--------------------------------------------------------------------------------------------------

-- The round picture next to a name: a player's headshot, an NPC's emoji, or 👤 for "someone".
function Formats.avatar(parent: Instance, actor, size: number): Frame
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
		local face = PhoneCatalog.npcFace(actor)
		emoji = if face then face.emoji else "🚗"
		frame.BackgroundColor3 = C.PanelLight
	elseif type(actor) == "table" and actor.k == "p" then
		emoji = "🙂" -- a Studio test player (no real avatar)
	end
	UI.label({ Text = emoji, Size = UDim2.fromScale(0.8, 0.8), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Parent = frame })
	return frame
end

--------------------------------------------------------------------------------------------------
-- The formats. Each returns Stage's info when it built a still (or nil), or errors / returns
-- false to fall back to a plain photo.
--------------------------------------------------------------------------------------------------

local BUILDERS = {}

function BUILDERS.photo(holder: Frame, post, look, w: number, h: number, opts)
	return Stage.build(holder, post, w, h, stageOpts(opts, { look = look }))
end

-- Impact-style text over the still (no stickers or burst: the text is the joke).
function BUILDERS.meme(holder: Frame, post, look, w: number, h: number, opts)
	local seed = seedOf(post)
	local pool = PhoneCatalog.memePool(post.kind, PhoneCatalog.captionKey(post))
	if #pool == 0 then
		return false
	end
	local pair = pool[roll(seed, SALT.meme, #pool)]
	local drawLook = table.clone(look)
	if drawLook.t == "polaroid" then
		drawLook.t = "none" -- no white instant-camera border round a meme
	end
	local shot = PhoneCatalog.Shots[drawLook.s]
	if shot and shot.hud then
		-- The meme lines sit where a dashcam or zoom HUD puts its text, as with news.
		drawLook.s = "classic"
		if shot.filter == false then
			drawLook.t = "none"
		end
	end
	-- filterText false: the filter keeps its tint, grain and scanlines but not its corner texts
	-- ("PLAY", "CAM 03"), which would sit under the white meme lines.
	local info = Stage.build(holder, post, w, h, stageOpts(opts, { look = drawLook, stickers = false, burst = false, pill = false, filterText = false }))
	local fields = PhoneCatalog.fields(post)
	local frame = formatFrame(holder, false)
	local z = frame.ZIndex
	local strokeWidth = math.max(1.5, w / 100)
	local function memeText(text: string, y: number, anchorY: number, name: string)
		local label = newText(frame, w, 22, {
			Name = name,
			AnchorPoint = Vector2.new(0.5, anchorY),
			Position = UDim2.fromScale(0.5, y),
			Size = UDim2.fromScale(0.94, 0.24),
			Font = Enum.Font.LuckiestGuy,
			Text = string.upper(PhoneCatalog.fill(text, fields)),
			TextYAlignment = if anchorY == 0 then Enum.TextYAlignment.Top else Enum.TextYAlignment.Bottom,
			ZIndex = z + 1,
		})
		outline(label, BLACK, strokeWidth)
	end
	if opts.compact then
		local short = pair.short or pair[3] or pair.top or pair[1]
		memeText(short or "", 0.03, 0, "Top")
	else
		memeText(pair.top or pair[1] or "", 0.03, 0, "Top")
		memeText(pair.bottom or pair[2] or "", 0.94, 1, "Bottom")
		newText(frame, w, 8, {
			Name = "Watermark",
			AnchorPoint = Vector2.new(1, 1),
			Position = UDim2.new(1, -3, 1, -1),
			Size = UDim2.new(0.5, 0, 0, math.max(8, math.floor(8 * w / DESIGN_WIDTH) + 1)),
			Font = Enum.Font.BuilderSansBold,
			Text = "made with HonkGram",
			TextXAlignment = Enum.TextXAlignment.Right,
			TextTransparency = 0.5,
			ZIndex = z + 1,
		})
	end
	return info
end

-- A breaking-news broadcast over the still.
function BUILDERS.news(holder: Frame, post, look, w: number, h: number, opts)
	local seed = seedOf(post)
	local key = PhoneCatalog.captionKey(post)
	local pool = PhoneCatalog.headlinePool(post.kind, key)
	if #pool == 0 then
		return false
	end
	local drawLook = table.clone(look)
	if drawLook.t == "polaroid" then
		drawLook.t = "none"
	end
	local shot = PhoneCatalog.Shots[drawLook.s]
	if shot and shot.hud then
		drawLook.s = "classic" -- a dashcam or chopper HUD would sit under the news graphics
		if shot.filter == false then
			drawLook.t = "none"
		end
	end
	local info = Stage.build(holder, post, w, h, stageOpts(opts, { look = drawLook, burst = false, pill = false }))
	local fields = PhoneCatalog.fields(post)
	local headline = string.upper(PhoneCatalog.fill(pool[roll(seed, SALT.headline, #pool)], fields))
	local weather = post.kind == "splashed"
	local frame = formatFrame(holder, false)
	local z = frame.ZIndex
	local tabColor = if weather then rgb(20, 90, 200) else rgb(200, 20, 30)
	local tabWidth = if weather then 0.4 else 0.3

	local function tab(y: number, height: number)
		local box = newFrame(frame, {
			Name = "Tab",
			Position = UDim2.fromScale(0.03, y),
			Size = UDim2.fromScale(tabWidth, height),
			BackgroundColor3 = tabColor,
			ZIndex = z + 1,
		})
		newText(box, w, 11, {
			Name = "Text",
			Size = UDim2.fromScale(0.9, 0.8),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Font = Enum.Font.Oswald,
			Text = if weather then "WEATHER ALERT" else "BREAKING",
			ZIndex = z + 2,
		})
	end

	local function headlineStrip(y: number, height: number, base: number)
		local strip = newFrame(frame, {
			Name = "Headline",
			Position = UDim2.fromScale(0.03, y),
			Size = UDim2.fromScale(0.94, height),
			BackgroundColor3 = WHITE,
			ZIndex = z + 1,
		})
		newText(strip, w, base, {
			Name = "Text",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(0.95, 0.86),
			Text = headline,
			TextColor3 = INK,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = z + 2,
		})
	end

	if opts.compact then
		tab(0.04, 0.13)
		headlineStrip(0.19, 0.22, 11)
		return info
	end

	tab(0.05, 0.12)
	local live = newFrame(frame, {
		Name = "Live",
		Position = UDim2.fromScale(0.03 + tabWidth + 0.02, 0.05),
		Size = UDim2.fromScale(0.17, 0.12),
		BackgroundColor3 = BLACK,
		BackgroundTransparency = 0.25,
		ZIndex = z + 1,
	})
	newText(live, w, 10, {
		Name = "Text",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.9, 0.8),
		Text = "🔴 LIVE",
		ZIndex = z + 2,
	})
	local logo = newFrame(frame, {
		Name = "Logo",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(0.97, 0.05),
		Size = UDim2.fromScale(0.18, 0.12),
		BackgroundColor3 = WHITE,
		ZIndex = z + 1,
	})
	corner(logo, 0.2)
	newText(logo, w, 11, {
		Name = "Text",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.9, 0.8),
		Font = Enum.Font.Oswald,
		Text = "JAM 7",
		TextColor3 = rgb(200, 20, 30),
		ZIndex = z + 2,
	})

	headlineStrip(0.62, 0.17, 12)
	local sub = newFrame(frame, {
		Name = "Location",
		Position = UDim2.fromScale(0.03, 0.79),
		Size = UDim2.fromScale(0.94, 0.09),
		BackgroundColor3 = rgb(18, 32, 78),
		ZIndex = z + 1,
	})
	newText(sub, w, 9, {
		Name = "Text",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.95, 0.84),
		Font = Enum.Font.BuilderSansBold,
		Text = locationOf(look) .. " · " .. clockText(post, seed),
		TextXAlignment = Enum.TextXAlignment.Left,
		ZIndex = z + 2,
	})

	-- The ticker: 4 lines from a seeded start, crossing the picture at one width per TickerSeconds.
	local lines = PhoneCatalog.Tickers
	if #lines > 0 then
		local strip = newFrame(frame, {
			Name = "Ticker",
			Position = UDim2.fromScale(0, 0.9),
			Size = UDim2.fromScale(1, 0.1),
			BackgroundColor3 = rgb(255, 214, 0),
			ClipsDescendants = true,
			ZIndex = z + 1,
		})
		local start = roll(seed, SALT.ticker, #lines)
		local picked = {}
		for index = 0, math.min(4, #lines) - 1 do
			table.insert(picked, lines[(start - 1 + index) % #lines + 1])
		end
		local text = table.concat(picked, "  ·  ") .. "  ·  "
		local size = math.max(7, math.floor(h * 0.1 * 0.72))
		local label = Instance.new("TextLabel")
		label.Name = "Text"
		label.BackgroundTransparency = 1
		label.AutomaticSize = Enum.AutomaticSize.X
		label.Size = UDim2.new(0, 0, 1, 0)
		label.AnchorPoint = Vector2.new(0, 0.5)
		label.Position = UDim2.fromScale(1, 0.5)
		label.Font = Enum.Font.BuilderSansBold
		label.TextSize = size
		label.TextColor3 = INK
		label.Text = text
		label.ZIndex = z + 2
		label.Parent = strip
		-- AnchorPoint goes 0 -> 1 while Position goes 1 -> 0: the label's left edge runs from the
		-- right edge of the strip to one label width past the left, whatever the text's length.
		-- Its length is estimated (it isn't laid out yet), only to keep the speed readable.
		local estimate = utf8.len(text) or #text
		local duration = PC.TickerSeconds * (1 + estimate * size * 0.5 / math.max(w, 1))
		local tween = TweenService:Create(
			label,
			TweenInfo.new(duration, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1),
			{ Position = UDim2.fromScale(0, 0.5), AnchorPoint = Vector2.new(1, 0.5) }
		)
		Stage.track(holder, tween)
		tween:Play()
	end
	return info
end

-- EXPECTATION (a drawn sunny, empty road) beside REALITY (the still).
function BUILDERS.split(holder: Frame, post, look, w: number, h: number, opts)
	local seed = seedOf(post)
	local pool = PhoneCatalog.expectPool(post.kind, PhoneCatalog.captionKey(post))
	if #pool == 0 then
		return false
	end
	local pick = pool[roll(seed, SALT.expect, #pool)]
	local frame = formatFrame(holder, false)
	local z = frame.ZIndex
	local bottom = 1 - math.clamp(tonumber(opts.safeBottom) or 0, 0, 0.6)

	-- Left: the expectation.
	local left = newFrame(frame, {
		Name = "Expectation",
		Size = UDim2.fromScale(0.5, 1),
		BackgroundColor3 = WHITE,
		ClipsDescendants = true,
		ZIndex = z,
	})
	gradient(left, rgb(120, 210, 255), rgb(255, 240, 190))
	local road = newFrame(left, {
		Name = "Road",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.fromScale(1, 0.3),
		BackgroundColor3 = rgb(90, 95, 105),
		ZIndex = z + 1,
	})
	for index = 1, 3 do
		newFrame(road, {
			Name = "Dash",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale((index - 0.5) / 3, 0.5),
			Size = UDim2.new(0.16, 0, 0, math.max(2, math.floor(h * 0.025))),
			BackgroundColor3 = rgb(245, 245, 235),
			ZIndex = z + 2,
		})
	end
	newText(left, w, 14, {
		Name = "Sun",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(0.97, 0.16),
		Size = UDim2.fromScale(0.22, 0.18),
		Text = "☀️",
		ZIndex = z + 1,
	})
	local emojiY = math.min(0.32, bottom - 0.3)
	newText(left, w, 40, {
		Name = "Emoji",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, math.max(0.3, emojiY)),
		Size = UDim2.fromScale(0.6, 0.3),
		Text = pick.emoji or pick[2] or "🚗",
		ZIndex = z + 2,
	})
	newText(left, w, 9, {
		Name = "Label",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, math.max(0.3, emojiY) + 0.17),
		Size = UDim2.fromScale(0.9, 0.13),
		Font = Enum.Font.BuilderSansBold,
		Text = pick.label or pick[1] or "",
		TextColor3 = INK,
		ZIndex = z + 2,
	})

	-- Right: reality. Its own panel, so Stage builds a half-width still in it.
	local panel = newFrame(frame, {
		Name = "Reality",
		Position = UDim2.fromScale(0.5, 0),
		Size = UDim2.fromScale(0.5, 1),
		BackgroundColor3 = C.Ink,
		ClipsDescendants = true,
		ZIndex = z,
	})
	local shot = if roll(seed, SALT.splitShot, 2) == 1 then "classic" else "tele"
	local drawLook = table.clone(look)
	if drawLook.t == "polaroid" then
		drawLook.t = "none"
	end
	local info = Stage.build(panel, post, w / 2, h, stageOpts(opts, { look = drawLook, shot = shot, burst = false, pill = false }))

	-- The strips go on top of both halves (siblings above the panel's StageRoot).
	for index, spec in { { left, "EXPECTATION", rgb(255, 225, 240), INK }, { panel, "REALITY", rgb(60, 60, 66), WHITE } } do
		local strip = newFrame(spec[1], {
			Name = "Strip",
			Size = UDim2.fromScale(1, 0.14),
			BackgroundColor3 = spec[3],
			ZIndex = (if index == 2 then panel.ZIndex else z) + FORMAT_Z,
		})
		newText(strip, w, 10, {
			Name = "Text",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(0.9, 0.78),
			Font = Enum.Font.Oswald,
			Text = spec[2],
			TextColor3 = spec[4],
			ZIndex = strip.ZIndex + 1,
		})
	end
	newFrame(frame, {
		Name = "Divider",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0),
		Size = UDim2.new(0, 2, 1, 0),
		BackgroundColor3 = WHITE,
		ZIndex = z + FORMAT_Z + 2,
	})
	return info
end

-- A text post from the NPC's Honker account.
function BUILDERS.honker(holder: Frame, post, look, w: number, h: number, opts)
	local seed = seedOf(post)
	local caption = PhoneCatalog.render(post)
	local frame = formatFrame(holder, true)
	frame.BackgroundTransparency = 0
	frame.BackgroundColor3 = WHITE
	gradient(frame, rgb(20, 24, 34), rgb(40, 46, 64))
	local z = frame.ZIndex
	local bottom = 1 - math.clamp(tonumber(opts.safeBottom) or 0, 0, 0.6)
	local cardTop = if opts.compact then 0.05 else 0.08
	local cardHeight = (if opts.compact then bottom - 0.03 else 0.92) - cardTop
	local card = newFrame(frame, {
		Name = "Card",
		Position = UDim2.fromScale(0.06, cardTop),
		Size = UDim2.fromScale(0.88, cardHeight),
		BackgroundColor3 = WHITE,
		ZIndex = z + 1,
	})
	corner(card, 0, math.max(4, math.floor(8 * w / DESIGN_WIDTH)))
	local cardW, cardH = w * 0.88, h * cardHeight
	local showFooter = not opts.compact
	local headerH = if showFooter then 0.22 else 0.3

	-- Header: avatar, name (✔️ for NPC accounts), @handle, 📯.
	local author = authorOf(post)
	local avatarSize = math.max(10, math.floor(cardH * headerH * 0.8))
	local pad = math.max(3, math.floor(cardW * 0.04))
	local avatar = Formats.avatar(card, author, avatarSize)
	avatar.AnchorPoint = Vector2.new(0, 0.5)
	avatar.Position = UDim2.new(0, pad, headerH / 2 + 0.02, 0)
	avatar.ZIndex = z + 2
	for _, child in avatar:GetDescendants() do
		if child:IsA("GuiObject") then
			child.ZIndex = z + 3
		end
	end
	local npc = type(author) == "table" and author.k == "n"
	local name = if type(author) == "table" and author.k == "x" then "Someone" else PhoneCatalog.actorName(author)
	local account = npc and PhoneCatalog.handleOf(author) or nil -- its "@handle" line, when it has one
	local textLeft = pad * 2 + avatarSize
	local nameWidth = UDim2.new(1, -(textLeft + pad + math.floor(cardH * headerH)), 0, 0)
	newText(card, w, 11, {
		Name = "Name",
		Position = UDim2.new(0, textLeft, 0.03, 0),
		Size = nameWidth + UDim2.fromScale(0, headerH * (if account then 0.55 else 0.9)),
		Text = name .. (if npc then " ✔️" else ""),
		TextColor3 = INK,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		ZIndex = z + 2,
	})
	if account then
		newText(card, w, 9, {
			Name = "Handle",
			Position = UDim2.new(0, textLeft, 0.03 + headerH * 0.55, 0),
			Size = nameWidth + UDim2.fromScale(0, headerH * 0.4),
			Font = Enum.Font.BuilderSansMedium,
			Text = "@" .. account,
			TextColor3 = rgb(120, 125, 135),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			ZIndex = z + 2,
		})
	end
	newText(card, w, 13, {
		Name = "Horn",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -pad, 0.03, 0),
		Size = UDim2.new(0, math.floor(cardH * headerH * 0.8), headerH * 0.8, 0),
		Text = "📯",
		ZIndex = z + 2,
	})

	-- Body: the caption (already masked for this viewer).
	local bodyTop = headerH + 0.04
	local bodyHeight = if showFooter then 0.5 else 1 - bodyTop - 0.05
	newText(card, w, 13, {
		Name = "Body",
		Position = UDim2.new(0, pad, bodyTop, 0),
		Size = UDim2.new(1, -pad * 2, bodyHeight, 0),
		Font = Enum.Font.BuilderSansBold,
		Text = caption,
		TextColor3 = INK,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		ZIndex = z + 2,
	})

	if showFooter then
		local devices = PhoneCatalog.HonkerDevices
		local device = if #devices > 0 then devices[roll(seed, SALT.device, #devices)] else "Steering Wheel"
		local grey = rgb(120, 125, 135)
		newText(card, w, 8, {
			Name = "When",
			Position = UDim2.new(0, pad, 0.78, 0),
			Size = UDim2.new(1, -pad * 2, 0.09, 0),
			Font = Enum.Font.BuilderSansMedium,
			Text = clockText(post, seed) .. " · Honker for " .. device,
			TextColor3 = grey,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = z + 2,
		})
		newText(card, w, 8, {
			Name = "Counts",
			Position = UDim2.new(0, pad, 0.88, 0),
			Size = UDim2.new(1, -pad * 2, 0.09, 0),
			Font = Enum.Font.BuilderSansBold,
			Text = commas(roll(seed, SALT.rehonks, 999)) .. " Rehonks · " .. commas(roll(seed, SALT.likes, 9999)) .. " Likes",
			TextColor3 = INK,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = z + 2,
		})
	end
	return nil
end

-- The caption as an inspirational quote on the NPC's colour.
function BUILDERS.quote(holder: Frame, post, look, w: number, h: number, opts)
	local seed = seedOf(post)
	local caption = PhoneCatalog.render(post)
	local id, personality = personalityOf(post)
	local base = personality and personality.color
	if typeof(base) ~= "Color3" then
		local paint = PhoneCatalog.Paint
		base = if #paint > 0 then paint[roll(seed, SALT.paint, #paint)] else rgb(90, 110, 160)
	end
	local top, low = base, UI.darken(base, 0.4)
	local luminance = 0.2126 * base.R + 0.7152 * base.G + 0.0722 * base.B
	if luminance > 0.85 then
		top, low = rgb(255, 190, 200), rgb(255, 220, 170)
	end
	local frame = formatFrame(holder, true)
	frame.BackgroundTransparency = 0
	frame.BackgroundColor3 = WHITE
	gradient(frame, top, low, roll(seed, SALT.quoteAngle, 4) * 45)
	local z = frame.ZIndex
	local bottom = 1 - math.clamp(tonumber(opts.safeBottom) or 0, 0, 0.6)

	-- The big faded emoji behind the words.
	local markSize = math.floor(h * 1.2)
	local mark = Instance.new("TextLabel")
	mark.Name = "Mark"
	mark.BackgroundTransparency = 1
	mark.AnchorPoint = Vector2.new(0.5, 0.5)
	mark.Position = UDim2.fromScale(0.78, 0.6)
	mark.Size = UDim2.fromOffset(markSize, markSize)
	mark.Rotation = -15
	mark.TextScaled = true
	mark.Text = if personality then personality.emoji else "🚗"
	mark.TextTransparency = 0.85
	mark.ZIndex = z + 1
	mark.Parent = frame

	local account = id and PhoneCatalog.Accounts[id] or nil
	local font = (account and account.quoteFont) or Enum.Font.Merriweather
	local textBottom = if opts.compact then bottom - 0.04 else 0.7
	local words = newText(frame, w, 16, {
		Name = "Quote",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.08),
		Size = UDim2.fromScale(0.84, math.max(0.2, textBottom - 0.08)),
		Font = font,
		Text = "\"" .. caption .. "\"",
		ZIndex = z + 2,
	})
	outline(words, rgb(20, 20, 30), math.max(1, w / 160), 0.6)

	if not opts.compact then
		local author = personality and personality.name or PhoneCatalog.actorName(authorOf(post))
		local byline = newText(frame, w, 9, {
			Name = "Byline",
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromScale(0.5, 0.74),
			Size = UDim2.fromScale(0.84, 0.11),
			Font = Enum.Font.BuilderSansMedium,
			Text = "— " .. author .. ", " .. locationOf(look),
			ZIndex = z + 2,
		})
		outline(byline, rgb(20, 20, 30), 1, 0.6)
	end
	return nil
end

--------------------------------------------------------------------------------------------------
-- Public
--------------------------------------------------------------------------------------------------

-- "tags" when the format draws the caption itself (honker, quote): the Feed shows only the
-- hashtags under it. "full" otherwise.
function Formats.captionMode(post): string
	if type(post) ~= "table" then
		return "full"
	end
	local look = PhoneCatalog.resolveLook(post)
	local spec = PhoneCatalog.Formats[look.f]
	return if spec and spec.captionInPicture then "tags" else "full"
end

-- Takes out everything a post put in `holder`: the format, the still (also the split format's
-- REALITY still) and every looping tween they registered (the news ticker, the REC blink).
function Formats.clear(holder: Instance)
	local frame = holder:FindFirstChild("Format")
	if frame then
		local panel = frame:FindFirstChild("Reality")
		if panel then
			Stage.clear(panel)
		end
	end
	Stage.clear(holder)
end

--[[
	Builds `post` into `holder` (a Frame of `w` x `h` design pixels) in the format its look names.
	opts (all optional):
	  compact     the phone's small feed: shorter texts, no ticker, no honker footer
	  safeBottom  fraction of the height covered at the bottom (the Feed's caption shade); the
	              still's stickers and HUD and the cards' text keep above it
	Returns Stage's info for the still, or nil for the card formats (honker, quote). A format that
	can't be drawn (its content is missing, or it errors) falls back to a plain photo.
]]
function Formats.build(holder: Frame, post, w: number, h: number, opts)
	opts = if type(opts) == "table" then opts else {}
	Formats.clear(holder)
	local look = PhoneCatalog.resolveLook(post)
	local builder = BUILDERS[look.f] or BUILDERS.photo
	local ok, result = pcall(builder, holder, post, look, w, h, opts)
	if ok and result ~= false then
		return result
	end
	if not ok then
		local message = tostring(result)
		if not warned[message] then
			warned[message] = true
			warn("[RoadRage] HonkGram format " .. tostring(look.f) .. " failed, drawing a photo: " .. message)
		end
	end
	Formats.clear(holder)
	if look.f == "photo" then
		return nil
	end
	local photoLook = table.clone(look)
	photoLook.f = "photo"
	local photoOk, info = pcall(BUILDERS.photo, holder, post, photoLook, w, h, opts)
	if photoOk then
		return info
	end
	local message = tostring(info)
	if not warned[message] then
		warned[message] = true
		warn("[RoadRage] HonkGram still failed: " .. message)
	end
	Formats.clear(holder)
	return nil
end

return Formats
