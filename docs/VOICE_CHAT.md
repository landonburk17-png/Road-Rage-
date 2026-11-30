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
| Talking to the player stuck next to you | Quick chat: 10 preset lines as bubbles over your car (built, `shared/QuickChat`) |
| Window down to yell (planned) | Quick chat "😤 MOVE!" and honks (built) |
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
- **🔇 Tune out:** sets the speaker's `AudioDeviceInput.AccessType = Deny` and `SetUserIdAccessList({...listeners who tuned them out})`, so their voice stops reaching you only. It also hides their quick-chat bubbles and stops their honks adding to your rage. It's a personal mute, not a report. Roblox's own mute, block and report stay one tap away in the Roblox menu. **Verify with two voice accounts in a live server:** if the access list doesn't block audio, the bubbles and honk parts still work and the voice part needs a different approach (for example a client-side `AudioInteractionGroup` change).
- **Drive away** is the main answer to someone you don't want to hear: leave their range.
- Nothing here records, stores or transmits audio.

### Yell-to-rage (`src/client/Controllers/VoiceRageController.luau`)
- Wires an `AudioAnalyzer` to **your own** `AudioDeviceInput` and reads `RmsLevel` 4x per second.
- Loudness above `Config.Rage.VoiceThreshold` is sent to the server as a single number from 0 to 1. The server clamps it, rate-limits it, and adds rage.
- **Privacy:** no audio is recorded, stored or transmitted by this feature. Only a loudness number. Say so on your game page; parents read those.
- **Caveat:** Roblox processes audio only on clients (analyzers always read 0 on the server), and `GetSpectrum` returns nothing for mic input. Developers have reported `RmsLevel` reading 0 for mic input in some setups. **Verify it on a real voice account before you advertise "scream to rage."** If it reads 0, the feature quietly does nothing and honking still works.
- Tune `VoiceThreshold` / `VoiceLoud` in playtests, because mics vary a lot.

## Planned voice features (in priority order)

1. **Window up / window down.** Toggle with a key. When the window is up, your voice is muffled to everyone else: insert an `AudioFilter` (low-pass) or `AudioEqualizer` between your `AudioDeviceInput` and the `AudioEmitter` the default voice setup creates. Roll the window down to really let someone have it. It's a great ritual and very clip-able.
2. **Megaphone game pass.** Longer voice range (`AudioEmitter` distance attenuation), **not** louder. Add an `AudioCompressor`/limiter so nobody can blast ears.
3. **Voice-reactive horn:** a "HONK" bubble that scales with how loud you yell.
4. **Car radio** (cosmetic): only audio you own or Roblox-made library audio.

Always look up the current Audio API docs before building these (`rbx-docs-search` via the Roblox Studio MCP, or create.roblox.com). The Audio API is newer and changes often.

## Safety rules for voice features
- Never build anything that rewards insulting a specific person, such as "points for making someone leave."
- Rage mechanics react to *how loud* you are, never *what* you say.
- Keep Roblox's mute and report flows easy to reach. Don't cover the top bar with UI.
- Loading tip: "Rage at the traffic, not the people."
- Voice abuse is Roblox's to moderate, but a game that *encourages* it gets reported more. Design the rage toward traffic.
