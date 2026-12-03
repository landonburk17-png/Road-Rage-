# Feature brief: first person and the in-car phone

Two features owned by the second contributor (setup and rules: `docs/CONTRIBUTING.md`). Build each
in its own new files and ship it in small PRs. Ask Landon before changing anything in `host/`.

Both must pass the pillars in `CLAUDE.md`: **1** traffic is the villain, **2** every rival is a
frenemy, **3** rage is a resource, **4** clip-able in 10 seconds, **5** fun without voice.

## 1. Go first person

**The clip (pillar 4):** a GTA-style cut from the chase camera into the driver's seat: hands on the
wheel, the brake lights of the jam through the windshield, the player in the next lane flipping you
off through their window. Press V (or a HUD button on touch) and back out the same way.

Suggested files: `src/client/Controllers/FirstPersonController.luau`, `Config.FirstPerson`
(key, field of view, head offset, look-around limits, blend time).

How the cameras work today, so you don't fight them:

- The host script `StarterPlayerScripts.RoadRageClient` owns the chase camera. It binds
  `RageChaseCamera` at `Enum.RenderPriority.Camera.Value + 1`, sets `CameraType = Scriptable` and
  writes `CFrame` / `FieldOfView` every frame. Its C key toggles near/far chase. Passengers: it
  follows the car of the player in their `RideIn` attribute.
- `EffectsController` adds shake and FOV punches at `Camera + 2` and undoes them at `Camera - 1`.
- `LobbyController` takes the camera at `Camera + 2` while you're in the party lobby.
- `AutoDriveController` doesn't touch the camera, so first person keeps working under Auto Drive.

So: bind after the host (`Camera + 2` or later) and overwrite its CFrame from a seat offset in the
car's frame; do nothing while the lobby camera is active (`LobbyService.isInLobby` on the server,
or the lobby's own client state); don't break EffectsController's shake and FOV (apply them on top,
or let them run after you). Don't edit the host camera: if a hook there is needed (for example a
`FirstPerson` Player attribute that it checks and skips on), describe it in the PR for Landon.

Watch out for:

- **Ride along**: a passenger has no car of their own (`VehicleService.getVehicle` is nil on
  purpose). First person for a passenger means the passenger seat RideService welds into the
  driver's car, not the driver's view.
- **Car bodies**: cars are part-built (`CarBody`, from `tools/car-preview`) or real mesh models
  (`CarModels`). Many have no interior. Hide what blocks the view locally
  (`LocalTransparencyModifier`) and consider a client-only cockpit (dash, wheel, mirror) that
  nobody else sees. Never change the car model on the server for this.
- **Fairness**: first person must not reveal anything the chase camera hides, and must not change
  handling. It's a view, nothing else.
- Mobile and gamepad: a touch button and a gamepad binding; look-around with a drag or the right stick.

## 2. The in-car phone (GTA 5's phone-while-driving)

**The rule that defines it: no driving penalty.** Holding the phone never changes handling, speed,
input or the camera. The only cost is split attention, so a skilled player can steer through the
stop-and-go while filming the guy beside them. That's the skill, and that's the clip.

**The clip (pillar 4):** you pull the phone up, frame the rival in the next lane mid-rage, snap it,
post it, and three people in the jam like it before the traffic moves.

Suggested files: `src/client/Controllers/PhoneController.luau` plus `Controllers/Phone/<App>.luau`
per app, `src/server/Services/PhoneService.luau`, `src/shared/PhoneCatalog.luau` (the apps and preset
texts), `Config.Phone`, one remote pair `PhoneAction` / `PhoneEvent` carrying `(action, arg)`.

The phone UI sits in a corner (bottom-left of the screen is free on most layouts; check `UI.Hud`)
and never covers the road ahead. One button or key (for example P / up on the d-pad) opens it.

### Apps (build in roughly this order)

| App | What it does | Pillar |
|---|---|---|
| 📷 Camera / selfie | Take a photo of the jam, flip to selfie. Ends in a post. | 4, 2 |
| 📰 Feed | Posts from drivers near you (same server, nearby first), ❤️ likes, one **trending** post per server. | 2, 4 |
| 💬 Texts / contacts | Message nearby players and people you've met in the jam. | 2, 5 |
| 🚗 Ride invite | From a contact: "ride with me" (calls into RideService, same rules as the lobby's invite). | 2 |
| 📻 Radio | Pick a station. Local only. Roblox-made or our own audio only. | 4 |
| 🗺️ Map | Where you are on the main road, nearby players, the open exits. Read only. | 1 |
| 🏆 Garage | Your collection at a glance; opens the existing GarageView. | return loop |
| ⭐ Rate a driver | Rate the player you just sat next to (thumbs up / honk). Feeds the frenemy loop. | 2, 3 |

### Platform rules (non-negotiable)

- **Photos.** Roblox's `CaptureService` saves captures to the player's own device and gallery, and
  can prompt the player to share them. Don't plan on showing one player's real screenshot to other
  players inside the game: check create.roblox.com/docs/reference/engine/classes/CaptureService first.
  The safe design: a feed post is a **moment rebuilt from game data** (who, which car, where, what
  happened, a caption from presets, maybe a ViewportFrame staging of the cars) that every client
  draws itself, while the real capture stays on the player's device for sharing outside Roblox.
- **Texts.** Start with preset messages and emoji replies (like jam quick chat in `QuickChat.luau`).
  Any free text another player sees is filtered on the server with `TextService:FilterStringAsync`
  (`Enum.TextFilterContext.PrivateChat` for one-to-one), only after checking the pair may chat
  (`TextChatService:CanUsersDirectChatAsync`, Roblox's chat age checks, blocks). Check the current
  chat guidelines (create.roblox.com/docs/chat/guidelines) before building free text; Roblox changes
  these rules often. Captions follow the same rules.
- **Rate limits on the server** for everything: posts, likes, texts, ratings, invites. Clamp text
  length. Validate that the target is a real player in the server and, where it matters, really nearby.
- **No audio.** The phone never records, sends or plays back a player's voice. The radio plays only
  audio we own or Roblox-made audio.
- **Fun without voice (pillar 5).** Every phone feature is text, presets, taps and emoji.
- **Ratings can't be a griefing tool.** Show a player only aggregate, positive-leaning results
  ("12 drivers rated you a legend"), cap how often one player can rate another, and never shame or
  rank a named player publicly.
- **Keep it out of the network where you can.** Radio, map and garage are local. Only posts, likes,
  texts, ratings and invites go through PhoneService.

### Out of scope for now

Paid phone items, camera filters for Robux, and anything that changes driving. Talk to Landon about
monetization first (`docs/MONETIZATION.md`).
