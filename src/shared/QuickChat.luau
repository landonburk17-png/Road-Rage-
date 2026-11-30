--!strict
--[[
	QuickChat: the preset lines players can pop over their car while stuck in the jam.

	This is the non-voice way to talk to the driver next to you (pillar 5: fun without voice).
	Lines are preset text written by us, so they don't need TextService filtering. If you ever
	add free-typed text, it MUST go through TextService:FilterStringAsync first.

	Keep lines aimed at the traffic and the situation, not at insulting a person.
	Order matters: on keyboard, line 1 is the 1 key ... line 10 is the 0 key.
]]

export type Line = {
	id: string,
	text: string,
	color: Color3?,
}

local Lines: { Line } = {
	{ id = "Hi", text = "👋 Hey neighbor!", color = Color3.fromRGB(120, 220, 255) },
	{ id = "Late", text = "⏰ I'm SO late" },
	{ id = "Stuck", text = "🐌 We are NOT moving" },
	{ id = "Move", text = "😤 MOVE!", color = Color3.fromRGB(255, 90, 70) },
	{ id = "Blinker", text = "🙄 Nice blinker" },
	{ id = "Sunday", text = "👵 SUNDAY DRIVER!" },
	{ id = "Lol", text = "😂 LOL" },
	{ id = "Truce", text = "🤝 Truce?", color = Color3.fromRGB(140, 230, 140) },
	{ id = "Respect", text = "🫡 Respect" },
	{ id = "Bye", text = "💨 Bye!", color = Color3.fromRGB(255, 210, 60) },
}

local ById: { [string]: Line } = {}
for _, line in Lines do
	ById[line.id] = line
end

return {
	Lines = Lines,
	ById = ById,
}
