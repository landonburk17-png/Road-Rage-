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
	  honker  a text post: the caption is the post, and there is no picture
	  quote   the caption as an inspirational quote card on the NPC's colour, no picture either

	The four picture formats put everything they add in one Frame named "Format" in the holder (the
	still itself is Stage's "StageRoot"), and Formats.clear takes both out and cancels the looping
	tweens (the news ticker) through Stage.track / Stage.clear.

	The two text formats (Formats.textFormat) are not pictures (2026-12-11, Landon: "impossible to
	read"). They used to be drawn inside the still's small rectangle with scaled text, which came out
	at 7 to 10 pixels; now the Feed writes a honker post's words itself at reading size, and
	Formats.quoteCard builds the quote card as tall as its words need. Formats.build draws a plain
	photo if it's ever handed one of them.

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
	quoteAngle = 32,
	paint = 33,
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

--------------------------------------------------------------------------------------------------
-- Text formats (honker, quote): words at reading size, never a still
--------------------------------------------------------------------------------------------------

-- Relative luminance (0 black to 1 white), for picking colours white text stays readable on.
local function luminance(color: Color3): number
	local function linear(c: number): number
		return if c <= 0.03928 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4
	end
	return 0.2126 * linear(color.R) + 0.7152 * linear(color.G) + 0.0722 * linear(color.B)
end

-- The quote card's two gradient colours and its ink, from the account's colour (a white car's
-- quote used to be white words on pale pink):
--   a bright, strong colour (the barber's yellow, a taxi) stays as it is, with dark words on it;
--   any other colour keeps its hue, made rich and dark enough for white words;
--   a grey, black or white has no hue to keep, so it gets one of QUOTE_HUES by the post's seed.
local QUOTE_HUES = { 0.60, 0.78, 0.94, 0.03, 0.47, 0.36, 0.67, 0.86 }
local QUOTE_MAX_LUMINANCE = 0.16 -- white on this is about 5 : 1
local QUOTE_BRIGHT_LUMINANCE = 0.42 -- INK on this (the card's darker end) is about 8 : 1
local function quoteColors(base: Color3, seed: number): (Color3, Color3, Color3)
	local hue, saturation, value = base:ToHSV()
	if saturation < 0.25 or value < 0.2 then
		hue = QUOTE_HUES[roll(seed, SALT.paint, #QUOTE_HUES)]
	else
		local low = Color3.fromHSV(hue, saturation, value * 0.86)
		if luminance(low) >= QUOTE_BRIGHT_LUMINANCE then
			return base, low, INK
		end
	end
	saturation = math.clamp(saturation, 0.6, 0.9)
	value = 0.78
	local top = Color3.fromHSV(hue, saturation, value)
	while luminance(top) > QUOTE_MAX_LUMINANCE and value > 0.3 do
		value -= 0.04
		top = Color3.fromHSV(hue, saturation, value)
	end
	return top, Color3.fromHSV(hue, saturation, value * 0.55), WHITE
end

-- "honker" or "quote" when the post is words only (the Feed draws no still for it), else nil.
function Formats.textFormat(post): string?
	if type(post) ~= "table" then
		return nil
	end
	local look = PhoneCatalog.resolveLook(post)
	local spec = PhoneCatalog.Formats[look.f]
	return if spec and spec.captionInPicture then look.f else nil
end

--[[
	The quote format: the caption (already masked for this viewer) as an inspirational quote on the
	account's colour, `width` design pixels wide and as tall as the words need. Returns the card.
	opts: compact (the phone's small feed: smaller words), size (the words' text size).
	The text is plain, never RichText, so a name in the caption can't be read as markup.
]]
function Formats.quoteCard(parent: Instance, post, width: number, opts): Frame
	opts = if type(opts) == "table" then opts else {}
	local compact = opts.compact == true
	local seed = seedOf(post)
	local caption = PhoneCatalog.render(post)
	local id, personality = personalityOf(post)
	local base = personality and personality.color
	if typeof(base) ~= "Color3" then
		local paint = PhoneCatalog.Paint
		base = if #paint > 0 then paint[roll(seed, SALT.paint, #paint)] else rgb(90, 110, 160)
	end
	local top, low, ink = quoteColors(base, seed)
	local padX = if compact then 10 else 14
	local padY = if compact then 10 else 14
	local card = newFrame(parent, {
		Name = "Quote",
		Size = UDim2.fromOffset(width, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = WHITE,
		ClipsDescendants = true,
	})
	corner(card, 0, UI.Radius.M)
	gradient(card, top, low, 90 + (roll(seed, SALT.quoteAngle, 3) - 2) * 35)
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.Padding = UDim.new(0, 0)
	layout.Parent = card
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, padX)
	padding.PaddingRight = UDim.new(0, padX)
	padding.PaddingTop = UDim.new(0, padY)
	padding.PaddingBottom = UDim.new(0, padY - 2)
	padding.Parent = card

	-- The big faded emoji behind the words. It hangs off a frame with no height, so the list layout
	-- places that frame and the card's height follows only the words.
	local anchor = newFrame(card, { Name = "Mark", Size = UDim2.new(1, 0, 0, 0), BackgroundTransparency = 1, LayoutOrder = 1 })
	local markSize = if compact then 64 else 84
	local mark = Instance.new("TextLabel")
	mark.Name = "Emoji"
	mark.BackgroundTransparency = 1
	mark.AnchorPoint = Vector2.new(1, 0)
	mark.Position = UDim2.new(1, padX + 6, 0, -padY + 4)
	mark.Size = UDim2.fromOffset(markSize, markSize)
	mark.Rotation = -12
	mark.TextScaled = true
	mark.Text = if personality then personality.emoji else "🚗"
	mark.TextTransparency = 0.82
	mark.Parent = anchor

	local account = id and PhoneCatalog.Accounts[id] or nil
	local words = Instance.new("TextLabel")
	words.Name = "Words"
	words.BackgroundTransparency = 1
	words.Size = UDim2.new(1, 0, 0, 0)
	words.AutomaticSize = Enum.AutomaticSize.Y
	words.Font = (account and account.quoteFont) or Enum.Font.Merriweather
	words.Text = "\"" .. caption .. "\""
	words.RichText = false
	words.TextSize = tonumber(opts.size) or (if compact then 13 else 15)
	words.LineHeight = 1.15
	words.TextWrapped = true
	words.TextColor3 = ink
	words.TextXAlignment = Enum.TextXAlignment.Center
	words.TextYAlignment = Enum.TextYAlignment.Top
	words.LayoutOrder = 2
	words.ZIndex = card.ZIndex + 1
	words.Parent = card

	local name = personality and personality.name or PhoneCatalog.actorName(authorOf(post))
	local byline = Instance.new("TextLabel")
	byline.Name = "Byline"
	byline.BackgroundTransparency = 1
	byline.Size = UDim2.new(1, 0, 0, if compact then 18 else 22)
	byline.Font = Enum.Font.BuilderSansMedium
	byline.Text = "— " .. name
	byline.TextSize = if compact then 11 else 12
	byline.TextColor3 = ink
	byline.TextTransparency = 0.2
	byline.TextTruncate = Enum.TextTruncate.AtEnd
	byline.TextXAlignment = Enum.TextXAlignment.Center
	byline.TextYAlignment = Enum.TextYAlignment.Bottom
	byline.LayoutOrder = 3
	byline.ZIndex = card.ZIndex + 1
	byline.Parent = card
	return card
end

--------------------------------------------------------------------------------------------------
-- Public
--------------------------------------------------------------------------------------------------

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
	Returns Stage's info for the still. A format that can't be drawn (its content is missing, or it
	errors) falls back to a plain photo, and so do the text formats (honker, quote), which have no
	still: the Feed never asks for one (Formats.textFormat).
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
