---
name: install-to-studio
description: Push this repo's Luau source (src/) into the Roblox place open in Studio using the Roblox Studio MCP, for teams not using Rojo. Use when asked to install, sync, update or push the game code into Studio.
---

# Install src/ into Studio (no Rojo)

Rojo is the better long-term workflow (`rojo serve` + the Rojo plugin). If the Studio MCP connection is flaky, `tools/make-test-place.ps1` builds a ready-to-play copy of the place instead (README, Option D). Use this skill when neither applies.

1. Call `list_roblox_studios` and pick the instance by name. **Confirm with the user which place you're about to modify**, because this edits their game. Studio must be in Edit mode (`get_studio_state`). The instance id changes whenever Studio switches between Play and Edit, so list again if a call fails.
2. Map files to instances exactly as `default.project.json` does:
   - `src/shared/<X>.luau` → `ReplicatedStorage.RoadRage.<X>` (ModuleScript)
   - `src/server/Main.server.luau` → `ServerScriptService.RoadRageServer.Main` (Script)
   - `src/server/Services/<X>.luau` → `ServerScriptService.RoadRageServer.Services.<X>` (ModuleScript)
   - `src/server/Util/<X>.luau` → `ServerScriptService.RoadRageServer.Util.<X>` (ModuleScript)
   - `src/client/Main.client.luau` → `StarterPlayer.StarterPlayerScripts.RoadRage.Main` (LocalScript)
   - `src/client/Controllers/<X>.luau` → `StarterPlayer.StarterPlayerScripts.RoadRage.Controllers.<X>` (ModuleScript)
   The containers (`RoadRage`, `RoadRageServer`, `Services`, `Util`, `Controllers`) are Folders. Don't touch the host game's own `ServerScriptService.RoadRage` Script, `ReplicatedStorage.RoadRageConfig` or `StarterPlayerScripts.RoadRageClient`.
3. **Compile-check first.** In the Edit datamodel, run `local fn, err = loadstring(source)` on each file. If `fn` is nil, stop and report `err` with the file name (this checks syntax only). If `loadstring` isn't available in that context, skip this step and rely on `/playtest`.
4. **Write the scripts.** For each file, use `execute_luau` (Edit datamodel) to find or create the instance and set its source. Pass the source as a long-bracket string, picking a level such as `[==[ ... ]==]` that doesn't appear in the file. Prefer `game:GetService("ScriptEditorService"):UpdateSourceAsync(script, function() return source end)` and fall back to setting `.Source`. Send one or a few files per call so each call stays small.
5. **Clean up.** If instances under the add-on folders no longer have a matching file, ask before removing them.
6. Run `/playtest`. **Don't save or publish the place unless the user asks.**
