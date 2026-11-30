---
name: add-sabotage
description: Add a new sabotage, boost, defense or chaos item to Rush Hour Rage (catalog entry, server effect, client effect, docs, optional Robux product). Use when asked to add or change anything players can buy in the sabotage shop.
---

# Add a sabotage item

1. **Design check.** Answer each in one line before writing code:
   - Which pillar does it serve? What's the 10-second clip (setup → escalation → payoff)?
   - What's the counterplay? Can Insurance block it? Can the victim escape it? Is it short?
   - Is it funny rather than cruel? If it stops someone from playing for more than ~8 seconds, shorten it.
2. **Catalog.** Add a `define({ ... })` in `src/shared/SabotageCatalog.luau` under the right kind. Required: `id` (unique PascalCase), `name`, `emoji`, `kind`, `target`, `effect`, `params`, `robuxPrice`, `cashPrice` (always give one, so everything stays earnable), `cooldown`, `description`. Only set `revengeAllowed = true` on cheap items. Leave `productId = 0`.
3. **Effect.**
   - A visual or physics effect on the victim's own screen or car: set `effect = "client"` and `params.clientEffect = "<Name>"`, then add `Effects.<Name>(data)` in `src/client/Controllers/EffectsController.luau`. Use `myCar()`, `push()`, `shake()`, `flash()` and `toast()`. Destroy or disconnect everything you create when the duration ends. If it moves the car, also set `params.physics` ("spin" | "speedCap" | "push") so server-simulated cars (Road_Rage_V2's) get it through `VehicleService.applyServerPhysics`, and skip the client physics when `data.serverPhysics` is true.
   - A traffic or world change: add `Effects.<name>(item, attacker, victim)` in `src/server/Services/SabotageService.luau`. Return `true` only if it actually happened, because a `false` refunds the buyer. Put reusable traffic logic in TrafficService's public API, not in SabotageService.
   - Don't touch the guardrails in `validate` / `execute`.
4. **Numbers.** Durations, counts and distances go in `params`, never hardcoded in a handler.
5. **Docs.** Add a row to the table in `docs/MONETIZATION.md`. If it creates a new clip moment, add it to `docs/VIRAL_PLAYBOOK.md` too.
6. **Robux product** (only if the user asks). Create the Developer Product in Creator Hub, or through Open Cloud with the Roblox Studio MCP `rbx-open-cloud-usage` skill after the user confirms the price. Paste the id into `productId`.
7. **Verify.** Run the `luau-reviewer` subagent on the change, then `/playtest`. Test with cash (Robux buttons stay hidden until `productId` is set). Items that target a player need a second player: Studio → Test → Clients and Servers → 2 players.
