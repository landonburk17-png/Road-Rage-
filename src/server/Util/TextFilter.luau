--[[
	TextFilter: the one way player-typed text becomes text other players may see (PhoneService's
	captions and comments; reuse it for any later "player-editable text").

	clean(raw, maxChars)  checks what a client sent before anything else touches it: a string, a byte
	                      size cap (before utf8.len, so a huge string costs nothing), valid UTF-8,
	                      control characters (newlines too) and invisible format characters (zero
	                      width, bidi overrides) turned into spaces, runs of spaces collapsed, trimmed,
	                      and at most maxChars characters. Returns the text ("" when only spaces were
	                      sent) or nil plus a reason ("type", "long", "utf8").
	broadcast(text, userId)  Roblox's filter for text every player in the server can see:
	                      TextService:FilterStringAsync(text, userId, PublicChat) and then
	                      GetNonChatStringForBroadcastAsync (create.roblox.com/docs/ui/text-filtering:
	                      the method for "text visible to all users", such as a sign). Once, inside
	                      pcall (it retries internally; callers must not). nil on any failure, and
	                      then the text must not be shown to anyone: there is deliberately no Studio fallback to the
	                      raw text. Call it once per submission (after the player presses send, never
	                      per keystroke), with the writer still in the server (it throws otherwise).

	Never log, store or send the raw text: only what broadcast returns.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextService = game:GetService("TextService")

local Config = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))

local TextFilter = {}

-- Characters that draw as nothing (or as a line break) but can hide or reorder text: zero-width
-- spaces and joiners, bidi marks and overrides, line and paragraph separators, word joiners, the
-- byte order mark, blank "filler" letters, interlinear annotation marks and Unicode tag characters
-- (invisible, used to smuggle text past readers). Emoji variation selectors (FE0F) stay.
local function invisible(code: number): boolean
	return (code >= 0x200B and code <= 0x200F)
		or (code >= 0x2028 and code <= 0x202E)
		or (code >= 0x2060 and code <= 0x206F)
		or (code >= 0xFFF9 and code <= 0xFFFB)
		or (code >= 0xE0000 and code <= 0xE007F)
		or code == 0xFEFF
		or code == 0x00AD -- soft hyphen
		or code == 0x061C -- Arabic letter mark
		or code == 0x180E -- Mongolian vowel separator
		or code == 0x115F or code == 0x1160 or code == 0x3164 or code == 0xFFA0 -- Hangul fillers
end

function TextFilter.clean(raw: any, maxChars: number): (string?, string?)
	if typeof(raw) ~= "string" then
		return nil, "type"
	end
	-- 4 bytes is the longest UTF-8 character; a little slack for spaces that get collapsed.
	if #raw > maxChars * 4 + 32 then
		return nil, "long"
	end
	if utf8.len(raw) == nil then
		return nil, "utf8"
	end
	local parts = {}
	for _, code in utf8.codes(raw) do
		if code < 32 or code == 127 or (code >= 0x80 and code < 0xA0) or invisible(code) then
			table.insert(parts, " ")
		else
			table.insert(parts, utf8.char(code))
		end
	end
	local text = table.concat(parts)
	text = string.gsub(text, "%s+", " ")
	text = string.match(text, "^%s*(.-)%s*$") or ""
	local length = utf8.len(text)
	if not length or length > maxChars then
		return nil, "long"
	end
	return text, nil
end

function TextFilter.broadcast(text: string, userId: number): string?
	-- One call, no retry loop: FilterStringAsync retries internally, and TextService's reference
	-- says to call it once per submission and not to retry when it throws. A failure costs the
	-- writer only Config.Phone.Text.Retry, and they can send again by hand.
	local ok, result = pcall(function()
		local filtered = TextService:FilterStringAsync(text, userId, Enum.TextFilterContext.PublicChat)
		return filtered:GetNonChatStringForBroadcastAsync()
	end)
	if ok and typeof(result) == "string" and result ~= "" then
		return result
	end
	if Config.Debug then
		-- The error only, never the text.
		warn("[RoadRage] Text filter failed: " .. (if ok then "empty result" else tostring(result)))
	end
	return nil
end

return TextFilter
