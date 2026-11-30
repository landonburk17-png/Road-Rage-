--!strict
--[[
	QuickChat: the preset lines players can pop over their car while stuck in the jam.

	This is the non-voice way to talk to the driver next to you (pillar 5: fun without voice).

	Roblox's preset-system guidelines (create.roblox.com/docs/chat/preset-system-guidelines) apply
	even though we wrote every line ourselves:
	  - JamService runs each line through TextService:FilterStringAsync before anyone else sees it.
	  - One line per Config.Jam.QuickChatCooldown (10 s) per player.
	  - Lines express gameplay intent or a game statement. No greetings, no farewells, no questions,
	    and no end punctuation (no ! ? or .), so a preset never looks like a typed chat message.
	  - Keep each line under 25 characters: Roblox wants presets moved to Quick Words by May 2027,
	    and that's the Quick Words limit (see the Status table in docs/GAME_DESIGN.md).
	  - At most 12 presets in the whole game (universe), counting any other preset system.
	  - Bubbles must look different from Roblox's own chat bubbles (JamController draws its own).
	Free-typed text is not allowed here at all.

	Keep lines aimed at the traffic and the situation, not at insulting a person.
	Order matters: on keyboard, line 1 is the 1 key ... line 10 is the 0 key.
]]

export type Line = {
	id: string,
	text: string,
	color: Color3?,
}

local Lines: { Line } = {
	{ id = "GoAhead", text = "👉 Go ahead", color = Color3.fromRGB(120, 220, 255) },
	{ id = "Late", text = "⏰ I'm SO late" },
	{ id = "Stuck", text = "🐌 We are NOT moving" },
	{ id = "Move", text = "😤 Move over", color = Color3.fromRGB(255, 90, 70) },
	{ id = "Blinker", text = "🙄 Nice blinker" },
	{ id = "Sunday", text = "👵 Sunday driver" },
	{ id = "Lol", text = "😂 LOL" },
	{ id = "Truce", text = "🤝 Truce", color = Color3.fromRGB(140, 230, 140) },
	{ id = "Respect", text = "👊 Respect" },
	{ id = "Leaving", text = "💨 Driving away", color = Color3.fromRGB(255, 210, 60) },
}

local ById: { [string]: Line } = {}
for _, line in Lines do
	ById[line.id] = line
end

return {
	Lines = Lines,
	ById = ById,
}
