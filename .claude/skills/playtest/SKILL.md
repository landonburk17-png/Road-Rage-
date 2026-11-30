---
name: playtest
description: Playtest Rush Hour Rage in Roblox Studio through the Roblox Studio MCP and report errors, traffic health and what was seen. Use after any code change, or when asked to test, run or check the game.
---

# Playtest

1. Call `list_roblox_studios` and pick the instance (confirm with the user if there's more than one). `get_studio_state` must show Edit mode, with the code installed (Rojo connected, `/install-to-studio` done, or the test copy from `tools/make-test-place.ps1` open).
2. Optional: set `Config.Debug = true` to get traffic counts in the Output. Revert it afterwards.
3. Start a play session with `start_stop_play` and wait about 10 seconds. The studio id may change when the mode switches; call `list_roblox_studios` again.
4. Read `get_console_output`. Look for `[RoadRage] Server started`, the demo-highway message, and any error or warning, especially lines starting with `[RoadRage]` and script stack traces. Fix errors before anything else.
5. Check state with `execute_luau` in the Server datamodel, for example:
   - `#workspace.RoadRage.TrafficCars:GetChildren()`: the NPC count. It should rise once a player drives onto the road; with nobody on it, traffic stays near the on-ramp.
   - `game.ReplicatedStorage.RoadRageRemotes:GetChildren()`: every remote should exist.
6. Take a `screen_capture` to see the HUD. In Road_Rage_V2 the player spawns in their car automatically: fire `StartCommute` from the Client datamodel (`game.ReplicatedStorage.RoadRageRemotes.StartCommute:FireServer()`), drive with `user_keyboard_input` (W), honk (H), open the shop (B).
7. Player-vs-player items need two players: Studio → Test → Clients and Servers → 2 players. This is manual, so tell the user.
8. Stop the session with `start_stop_play`. Report the errors found and fixed, the NPC count, what you saw, and what you couldn't test. Voice can't be tested in Studio, and Robux purchases need product ids.
