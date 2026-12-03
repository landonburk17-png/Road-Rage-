---
name: add-npc-driver
description: Add or tune an annoying NPC driver personality (e.g. Rubbernecker, Lost Tourist) in Rush Hour Rage's traffic system. Use when asked to add, change or rebalance NPC drivers or traffic behaviour.
---

# Add an NPC driver

1. **Pitch it in one line.** What real-world driver does everyone hate, and what will the player see and feel within 5 seconds of meeting them?
2. **Add an entry** to `List` in `src/shared/DriverPersonalities.luau`. Start from the closest existing driver and change:
   - `speedFactor` {min, max} x lane speed, `headway` (seconds), `minGap` (studs), `accel` / `decel`, `laneChange` (0..1), `politeness` (0..1)
   - `honkReaction`: `"yield"` | `"spite"` | `"brakeCheck"` | `"ignore"`
   - `keepLane` (1 = fast lane, -1 = rightmost), `weight` (spawn share; Commuter is 10), `body` (`"Compact"` | `"Sedan"` | `"Sports"` | `"Truck"` | `"Bus"`), `color`, `emoji`, `label`
   - Reuse existing quirk flags where you can: `brakeCheckChance`, `wobble`, `stallChance`, `distractedChance`, `ghostBlinker`, `zipperJerk`, `cutsOffPlayers`.
3. **New behaviour, only if needed.** Add an optional field to the `Personality` type and implement it in `src/server/Services/TrafficService.luau`:
   - `behaviours()` for timed quirks
   - `considerLaneChange()` for lane logic
   - `simStep()` for speed overrides
   Keep per-car state in the car table created in `spawnCar` and initialise it there. Stay O(cars) per step, and never create Instances every frame.
4. **Keep weights sane.** All the annoying drivers together should stay at or below about half of traffic, or nothing stands out anymore.
5. **Docs.** Add the driver to the cast table in `docs/GAME_DESIGN.md` and remove it from the backlog list.
6. **Verify** with `/playtest`. Confirm it spawns (`Config.Debug = true` prints car counts), its name tag shows, and the quirk is visible within a few minutes in the jam.
