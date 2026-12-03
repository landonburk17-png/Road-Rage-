---
name: ship-check
description: Pre-publish checklist for Rush Hour Rage covering Roblox compliance, monetization fairness, quality, performance and storefront/viral readiness. Use before publishing an update or when asked whether the game is ready to ship.
---

# Ship check

Run the `roblox-compliance` subagent on the repo, then go through this list. Mark each item ✅ / ❌ / ⚠️ with a one-line reason.

**Compliance**
- [ ] ProcessReceipt: a single handler, idempotent, `OwnProcessReceipt` set correctly for this game.
- [ ] No paid random items, or odds shown and `PolicyService` respected.
- [ ] All player-written text filtered with `TextService`.
- [ ] Product names and descriptions match behaviour; blockable items mention Insurance.
- [ ] Audio and assets are ours or Roblox-made; `Config.Sounds` ids work.
- [ ] Anti-grief guardrails unchanged (diff `validate` / `execute` in SabotageService).
- [ ] The Maturity & Compliance questionnaire reflects the voice and social features.

**Quality**
- [ ] `/playtest` is clean: no `[RoadRage]` errors, NPCs spawn and despawn, jam pay lands after a minute of play, a cash purchase works.
- [ ] `Config.Debug = false`; `Config.Demo.BuildIfMissing` is right for the live map.
- [ ] Mobile: HUD buttons are usable (Device Simulator, via the `rbx-device-simulator-lua` Roblox skill).
- [ ] Performance: NPC count stays at or below `Config.Traffic.MaxCarsHard`, and server frame time is healthy (`rbx-perf-profiling` skill if unsure).

**Storefront and viral**
- [ ] Title has a fresh update tag; the description has the update log and search keywords.
- [ ] Icon and thumbnails are current, with an A/B test running if possible.
- [ ] This update has something new and clip-able, and the title calls it out.
- [ ] Analytics funnel events are still firing.
