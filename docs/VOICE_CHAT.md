# Voice Chat Design

## The reality check (read first)
- Since early 2026, Roblox requires an **age check** (facial age estimation or ID) before *any* chat, text or voice. Users are placed in age groups and mostly chat within nearby groups.
- **Voice is 13+ only**, it's restricted further for younger teens, and it's unavailable in some regions.
- So **a large share of your players will never hear voice.** The game must be fully fun without it. Voice is a multiplier on top: it makes moments louder and funnier, and it makes clips better.

Rule: **every voice feature ships with a non-voice equivalent.**

| Voice feature | Non-voice equivalent |
|---|---|
| Yelling at the driver beside you | Honk + floating "📯 HONK!" bubble (built) |
| Yell-to-rage (mic fills the rage meter) | Honk, sabotages and traffic fill it too (built) |
| Talking to the player stuck next to you | Quick chat: 10 preset lines as bubbles over your car (built, `shared/QuickChat`). Follows Roblox's preset rules (filtered by `TextService`, one line per 10 s) and Roblox chat permissions; players without chat still have honks, the window and snacks |
| Window down to yell, window up to muffle (built) | Window state also gates 🍩 snacks and 💦 water balloons, and shows a bubble (built) |
| Muting someone you don't like | Tune out hides their bubbles and honk rage too (built) |

## Setup in Studio
1. Game Settings → Communication → turn on **Microphone** (voice chat) for the experience.
2. Select **VoiceChatService** in the Explorer:
   - `UseAudioApi` = **Enabled** (routes voice through the Audio API: `AudioDeviceInput` → `AudioEmitter` objects)
   - `EnableDefaultVoice` = **true** (Roblox creates an `AudioDeviceInput` for each voice-eligible player, parented to their `Player`)
3. Voice can't be fully tested in a solo Studio playtest. Test in a live server with two voice-enabled accounts.

## What's built

### Proximity voice in cars
Default Roblox spatial voice comes from each player's character, and characters sit in the cars. Pulling up next to someone puts you in earshot. That's the core "yell at the guy next to you" moment, and it costs zero code.

### The jam: who you can hear (`JamService`)
The whole game is built around voice range. Traffic is bumper to bumper, so you spend most of the game within earshot of someone. The "STUCK NEXT TO" card lists everyone inside `Config.Jam.ChatRadius` (45 studs). Keep that radius a bit under the real voice range so "next to you" on the HUD means you can actually hear each other. **Check the default voice range in Studio** (the `AudioEmitter` under a character and its distance attenuation) and adjust `ChatRadius` to match.

- **🎙 icon:** shown when the neighbour has an `AudioDeviceInput` (Roblox only creates one for voice-eligible players).
- **🔇 Tune out:** sets each voice device's `AudioDeviceInput.AccessType = Deny` and `SetUserIdAccessList({...})` with everyone who tuned that speaker out **and** everyone that speaker tuned out, so voice is blocked both ways: the person you muted can't keep listening to you either. It also hides their quick-chat bubbles and stops their honks adding to your rage. It's a personal mute, not a report, and the muted player is never told (to them your window just looks up; with voice they hear silence rather than a muffle, so an attentive player can tell). Roblox's own mute, block and report stay one tap away in the Roblox menu. **Verify with two voice accounts in a live server:** if the access list doesn't block audio, the bubbles and honk parts still work and the voice part needs a different approach (for example a client-side `AudioInteractionGroup` change).
- **Drive away** is the main answer to someone you don't want to hear: leave their range.
- Nothing here records, stores or transmits audio.

### Quick chat and Roblox's preset rules
Quick chat is a custom preset system, so Roblox's [preset-system guidelines](https://create.roblox.com/docs/chat/preset-system-guidelines) apply (enforced since April 26, 2026):
- Every line goes through `TextService:FilterStringAsync` (JamService filters each line once per sender and caches it; if filtering fails live, the line isn't shown).
- At most one line per 10 s per player (`Config.Jam.QuickChatCooldown`); the 💬 button shows the countdown.
- Lines are gameplay statements: no greetings, farewells, questions or end punctuation, under 25 characters.
- **By May 2027, Roblox wants preset phrases moved to [Quick Words](https://create.roblox.com/docs/chat/quick-words)**, which are set up in Creator Hub (Configure → Chat → Quick Words) and show in the Roblox chat window. No code API for sending one or drawing it as a bubble over a car is documented yet, so this needs a decision (and a fresh look at the docs) before then. It's in the Status table in `GAME_DESIGN.md`.

### Looking to chat (`MatchService`, `Config.Match`)
Matchmaking never needs voice and never touches audio. It only decides who ends up next to whom.
- Players opt in with the 🔍 toggle. Nobody who didn't ask is ever matched or moved.
- A pair is only made when `JamService.canTalk` says they can actually talk: both have voice (`AudioDeviceInput`), or `TextChatService:CanUsersChatAsync` allows it. A player with no voice and chat off is told matching can't help them and pointed at honks and snacks.
- The server can't read Roblox block lists, so the client passes on a match with someone it has blocked (`JamAction "pass"`), and that pair is never matched again that session. The pass is retried once a second until the server drops the match, because the block list can load after the match is made. **Check in a live server** that `CanUsersChatAsync` also returns false for blocked pairs; the client pass covers it either way.
- Tune-outs are respected both ways. Tuning out your match ends it 1.5-3.5 s later, and the other side sees the same "moved on" as an ordinary skip. The queue count a player sees leaves out anyone they can't be paired with, so a block or a mute never shows there either.
- A matched pair prefers voice with voice and text with text (`SameMicBonus`), but mixed pairs still match and use quick chat.

### Window up / window down (`JamService`, `Config.Window`)
- V or the WINDOW button. Windows start **down** (the jam is social).
- **Up:** JamService puts an `AudioFilter` (`Lowpass12dB`, `MuffleFrequency` Hz) between your `AudioDeviceInput` and every `Wire` leaving it (found with `GetConnectedWires("Output")` plus a search of your Player and Character), so you sound like you're behind glass. **Down:** the filter's `Bypass = true`. It re-routes again after a respawn, because the default voice setup wires a fresh `AudioEmitter`.
- Non-voice side: the window also gates 🍩 snacks and 💦 water balloons (a closed window blocks both), and a "⬆ Window up" bubble shows over your car.
- **Verify with two voice accounts in a live server:** that the muffle is audible, that respawning keeps it, and that Tune out still blocks a muffled speaker. If the default wires live somewhere the server can't see, `wiresFrom` finds none and nothing happens (no error); turn on `Config.Debug` and look for `[RoadRage] Window muffle found no voice wires`.
- Nothing is recorded or transmitted; only the sound's tone changes for listeners.

### Yell-to-rage (`src/client/Controllers/VoiceRageController.luau`)
- Wires an `AudioAnalyzer` to **your own** `AudioDeviceInput` and reads `RmsLevel` 4x per second.
- Loudness above `Config.Rage.VoiceThreshold` AND above 1.6x your own usual mic level (`VoiceOverUsual`, a slow average, so talking or music in the room doesn't count) is sent to the server as a single number from 0 to 1. The server clamps and rate-limits it and pays only for yell-shaped bursts: nothing in the first half second, at most 6 seconds per yell, a 30-second lockout for noise that never pauses, and at most 20 rage a minute (RageService "Yelling"). Since the 2026-12-10 rework this is the fast way to Rage Mode (about 5 minutes against 25 by just playing), so players with voice rage more often; everyone still gets there without it.
- **Privacy:** no audio is recorded, stored or transmitted by this feature. Only a loudness number. Say so on your game page; parents read those.
- **Caveat:** Roblox processes audio only on clients (analyzers always read 0 on the server), and `GetSpectrum` returns nothing for mic input. Developers have reported `RmsLevel` reading 0 for mic input in some setups. **Verify it on a real voice account before you advertise "scream to rage."** If it reads 0, the feature quietly does nothing and honking still works.
- Tune `VoiceThreshold` / `VoiceLoud` in playtests, because mics vary a lot.

## Planned voice features (in priority order)

1. **Megaphone game pass.** Longer voice range (`AudioEmitter` distance attenuation), **not** louder. Add an `AudioCompressor`/limiter so nobody can blast ears.
2. **Voice-reactive horn:** a "HONK" bubble that scales with how loud you yell.
3. **Car radio** (cosmetic): only audio you own or Roblox-made library audio.

Always look up the current Audio API docs before building these (`rbx-docs-search` via the Roblox Studio MCP, or create.roblox.com). The Audio API is newer and changes often.

## Safety rules for voice features
- Never build anything that rewards insulting a specific person, such as "points for making someone leave."
- Rage mechanics react to *how loud* you are, never *what* you say.
- Keep Roblox's mute and report flows easy to reach. Don't cover the top bar with UI.
- Loading tip: "Rage at the traffic, not the people."
- Voice abuse is Roblox's to moderate, but a game that *encourages* it gets reported more. Design the rage toward traffic.
