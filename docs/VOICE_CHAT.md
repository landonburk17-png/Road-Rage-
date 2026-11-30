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
| Window down to yell (planned) | Quick-chat wheel: "MOVE!", "Nice blinker 🙄", "SUNDAY DRIVER 👵", "😤" (planned) |

## Setup in Studio
1. Game Settings → Communication → turn on **Microphone** (voice chat) for the experience.
2. Select **VoiceChatService** in the Explorer:
   - `UseAudioApi` = **Enabled** (routes voice through the Audio API: `AudioDeviceInput` → `AudioEmitter` objects)
   - `EnableDefaultVoice` = **true** (Roblox creates an `AudioDeviceInput` for each voice-eligible player, parented to their `Player`)
3. Voice can't be fully tested in a solo Studio playtest. Test in a live server with two voice-enabled accounts.

## What's built

### Proximity voice in cars
Default Roblox spatial voice comes from each player's character, and characters sit in the cars. Pulling up next to someone puts you in earshot. That's the core "yell at the guy next to you" moment, and it costs zero code.

### Yell-to-rage (`src/client/Controllers/VoiceRageController.luau`)
- Wires an `AudioAnalyzer` to **your own** `AudioDeviceInput` and reads `RmsLevel` 4x per second.
- Loudness above `Config.Rage.VoiceThreshold` is sent to the server as a single number from 0 to 1. The server clamps it, rate-limits it, and adds rage.
- **Privacy:** no audio is recorded, stored or transmitted by this feature. Only a loudness number. Say so on your game page; parents read those.
- **Caveat:** Roblox processes audio only on clients (analyzers always read 0 on the server), and `GetSpectrum` returns nothing for mic input. Developers have reported `RmsLevel` reading 0 for mic input in some setups. **Verify it on a real voice account before you advertise "scream to rage."** If it reads 0, the feature quietly does nothing and honking still works.
- Tune `VoiceThreshold` / `VoiceLoud` in playtests, because mics vary a lot.

## Planned voice features (in priority order)

1. **Window up / window down.** Toggle with a key. When the window is up, your voice is muffled to everyone else: insert an `AudioFilter` (low-pass) or `AudioEqualizer` between your `AudioDeviceInput` and the `AudioEmitter` the default voice setup creates. Roll the window down to really let someone have it. It's a great ritual and very clip-able.
2. **Megaphone game pass.** Longer voice range (`AudioEmitter` distance attenuation), **not** louder. Add an `AudioCompressor`/limiter so nobody can blast ears.
3. **Quick-chat wheel** for non-voice players: preset rage lines that pop over your car as speech bubbles. Preset text only, so no filtering is needed.
4. **Voice-reactive horn:** a "HONK" bubble that scales with how loud you yell.
5. **Car radio** (cosmetic): only audio you own or Roblox-made library audio.

Always look up the current Audio API docs before building these (`rbx-docs-search` via the Roblox Studio MCP, or create.roblox.com). The Audio API is newer and changes often.

## Safety rules for voice features
- Never build anything that rewards insulting a specific person, such as "points for making someone leave."
- Rage mechanics react to *how loud* you are, never *what* you say.
- Keep Roblox's mute and report flows easy to reach. Don't cover the top bar with UI.
- Loading tip: "Rage at the traffic, not the people."
- Voice abuse is Roblox's to moderate, but a game that *encourages* it gets reported more. Design the rage toward traffic.
