--[[
	Phone/SnapText: the words on a 📷 snap. A snap is the author's own picture, so the typed caption
	they add goes ON the photo, story style (a band across it, white text with an outline), instead
	of in the box under it that other posts use.

	Only the caption the server sent this phone is drawn: post.t, filtered by Roblox and sent only to
	viewers Roblox lets read that writer (PhoneService), exactly like the box under other posts. The
	text is plain (never RichText), so typed markup stays text. The author's own draft shows what
	they're typing as they type it (Feed's caption box): that's their own words on their own screen,
	and the post itself only ever shows the filtered copy.

	It lives in the still's holder as a frame named "SnapText", above everything Phone/Stage and
	Phone/Formats draw (their frames use the holder's ZIndex + 1 to + 12) and under the phone's
	caption shade (+ 20), so Formats.clear leaves it alone and a still rebuilt on scroll keeps it.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextService = game:GetService("TextService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local PhoneSnap = require(Shared:WaitForChild("PhoneSnap"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))

local CAM = Config.PhoneCamera

local SnapText = {}

function SnapText.isSnap(post): boolean
	return type(post) == "table" and post.kind == PhoneSnap.KIND
end

function SnapText.clear(holder: Instance?)
	local old = holder and holder:FindFirstChild("SnapText")
	if old then
		old:Destroy()
	end
end

-- Draws `text` over the photo in `holder` (or takes it off for nil / ""). Plain text only.
function SnapText.paint(holder: Instance?, text: string?)
	if not holder or not holder:IsA("GuiObject") then
		return
	end
	SnapText.clear(holder)
	if type(text) ~= "string" or text == "" then
		return
	end
	-- Design pixels (the phone's canvas is scaled by a UIScale, so AbsoluteSize would count it twice).
	local height = holder.Size.Y.Offset
	local size = math.clamp(math.floor((if height > 0 then height else 120) * 0.12), 11, 22)
	local band = UI.new("Frame", {
		Name = "SnapText",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, CAM.TextBandY),
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.45,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		ZIndex = holder.ZIndex + 15,
		Parent = holder,
	}, {
		UI.padding(3, 8),
	})
	-- At most half the photo (so it never runs under a phone's caption shade), in whole lines, with
	-- "..." on the last one when it doesn't all fit.
	local lineH = math.ceil(size * 1.2)
	local maxLines = math.max(1, math.floor((math.floor(height * 0.5) - 6) / lineH))
	local wide = math.max(20, holder.Size.X.Offset - 16)
	local ok, fit = pcall(TextService.GetTextSize, TextService, text, size, UI.Font, Vector2.new(wide, 10000))
	local lines = if ok then math.max(1, math.ceil(fit.Y / lineH - 0.05)) else maxLines
	local textH = math.min(lines, maxLines) * lineH
	local label = UI.label({
		Name = "Words",
		Text = text,
		RichText = false,
		TextScaled = false,
		TextWrapped = true,
		TextTruncate = Enum.TextTruncate.AtEnd,
		TextSize = size,
		Font = UI.Font,
		TextColor3 = Color3.new(1, 1, 1),
		Size = UDim2.new(1, 0, 0, textH),
		ZIndex = holder.ZIndex + 16,
		Parent = band,
	})
	local outline = Instance.new("UIStroke")
	outline.Color = Color3.new(0, 0, 0)
	outline.Thickness = 1.5
	outline.Parent = label
end

return SnapText
