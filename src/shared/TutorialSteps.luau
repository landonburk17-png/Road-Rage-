--!strict
--[[
	TutorialSteps: the new-player tutorial's coach cards, in order (Config.Tutorial).

	Content only. TutorialController shows them and decides when each one is done; TutorialService
	checks the parts that matter on the server (the honk, the free rage) and saves the result.

	Each step:
	  id       stable name, also sent to the server and logged in the onboarding funnel. Keep stable.
	  title    the card's headline (display font, short).
	  body     what to do, for keyboards. `{honk}` `{rage}` `{shop}` `{seek}` become the key names.
	  touch    the same for phones and tablets (no keys).
	  noToken  the shop step's body when the player has no free Nitro token left.
	  done     the line shown with ✅ when the step is finished.
	  reveals  HUD pieces that appear when this step starts (until then they stay hidden):
	           "menu" (the left menu bar and its tab), "chat", "away", "people" (the 👥 button and
	           neighbours panel), "auto", "phone". Anything not revealed by a step comes back at the end.

	Pillars: 1 (traffic is the villain: honk at it), 3 (rage is a resource: the first Rage Mode),
	2 (frenemies: the shop and a free boost), and the core game, chatting in the jam (Find someone).
	Every step works alone in an empty server and without voice (pillar 5).
]]

export type Step = {
	id: string,
	title: string,
	body: string,
	touch: string,
	noToken: string?,
	done: string,
	reveals: { string },
}

local Steps: { Step } = {
	{
		id = "honk",
		title = "📯 HONK AT THE TRAFFIC",
		body = "Traffic is the villain. Lean on that horn: press {honk} or click HONK.",
		touch = "Traffic is the villain. Lean on that horn: tap HONK.",
		done = "That'll show them.",
		reveals = {},
	},
	{
		id = "rage",
		title = "🤬 RAGE MODE",
		body = "Rage builds slowly while you play. Your first tank is on us: press {rage} and blow the traffic away!",
		touch = "Rage builds slowly while you play. Your first tank is on us: tap RAGE and blow the traffic away!",
		done = "Now THAT is a commute.",
		reveals = {},
	},
	{
		id = "shop",
		title = "🔥 THE SABOTAGE SHOP",
		body = "Spend 🔩 Bolts on pranks for other drivers and boosts for you. Your free 🔥 Nitro works solo: open the SHOP ({shop}) and tap 🎟️ on Nitro.",
		touch = "Spend 🔩 Bolts on pranks for other drivers and boosts for you. Your free 🔥 Nitro works solo: open the SHOP and tap 🎟️ on Nitro.",
		noToken = "Spend 🔩 Bolts on pranks for other drivers and boosts for you. Open the SHOP ({shop}) and have a look.",
		done = "Save the 🟤 Mud Splat for a real rival.",
		reveals = { "menu" },
	},
	{
		id = "chat",
		title = "💬 THE JAM IS A CHAT ROOM",
		body = "Pull up beside other drivers to talk, or press {seek} to Find someone and the traffic brings you together. 🚨 SIREN gets you away any time.",
		touch = "Pull up beside other drivers to talk, or tap 🔍 Find someone and the traffic brings you together. 🚨 SIREN gets you away any time.",
		done = "You're ready. Good luck out there!",
		reveals = { "chat", "away", "people" },
	},
}

-- While the sabotage items are off (Config.Sabotage.ItemsEnabled), the shop card would point at a
-- SHOP that isn't there, so it is left out and the menu bar it revealed comes with the next card.
-- Filtered here, so the server (TutorialService) and the client count the same steps.
local Config = require(script.Parent:WaitForChild("Config")) :: any
if not Config.Sabotage.ItemsEnabled then
	local kept: { Step } = {}
	local carry: { string } = {}
	for _, step in Steps do
		if step.id == "shop" then
			for _, piece in step.reveals do
				table.insert(carry, piece)
			end
		else
			for _, piece in carry do
				table.insert(step.reveals, piece)
			end
			table.clear(carry)
			table.insert(kept, step)
		end
	end
	Steps = kept
end

return Steps
