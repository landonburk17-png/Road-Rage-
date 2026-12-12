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

**Built so far (2026-12-04, not yet run in Studio): first person with the phone.** Opening the phone
glides the camera into your seat (`Config.FirstPerson.WithPhone`, `BlendIn` / `BlendOut`) and closing
it glides back out, Landon's "use the phone in first person while driving, like GTA". It's a view
only: no handling, speed or input change. `FirstPersonController` (bound at `Camera + 2`) blends from
the host camera's CFrame / FOV / Focus to an eye point measured from each car's own visible parts
(left of centre, behind the windscreen so always in the cab, under the roof and above the hood line;
`Config.FirstPerson.HeadOffset`), with a small lean, head bob and look into bends from the car's
yaw rate. The host's own FOV is put back at `Camera - 1` so its smoothing never starts from ours.
Your car's roof, pillars, windscreen and rear and your character are hidden locally
(`LocalTransparencyModifier`, put back on the way out); everything ahead of the windscreen stays, and
so does a one-piece mesh shell the eyes sit inside. A client-only cockpit under the camera (dash
with a strip of the car's paint, a steering wheel turned by the car's yaw rate, a speedometer glow, a
decorative rear-view mirror that shows nothing) and a 3D forearm and hand holding the phone
(`PhoneController.frameRect()` says where the phone is, placed at `Camera + 4`, after the shakes, so
it stays with the phone on screen; since the next paragraph's change it holds a 3D handset with the
phone's UI on it) complete the shot. Opening the party lobby closes the phone. Passengers look from the
Seat RideService welded in. Inactive in the party lobby and without a car.

**The phone in your hand (2026-12-04, built in a cloud session, not yet run in Studio).** Landon:
"make the player hold up the phone in their hand while in the car, in their left hand, like the phone
is modeled in their hand with the current phone's UI". In first person the left hand now holds a 3D
handset (`Controllers/HeldPhone`, a helper of FirstPersonController; numbers in
`Config.FirstPerson.PhoneModel`): a dark rounded body a little wider than the UI, a glass, a camera
bump on the back and a soft `SurfaceLight` glow on your hand, with the hand's thumb and fingers on its
edges. The phone's own UI, the very `Phone` Frame PhoneController builds (never a copy), is moved onto
its screen: `PhoneController.mount(holder)` reparents it into a `SurfaceGui` in PlayerGui
(`RoadRageHeldPhone`, `Adornee` = an invisible 0.1-stud `Screen` part, `Face` Back, `FixedSize`,
`CanvasSize` = the 2D frame's design pixels x `CanvasScale` with a UIScale undoing it, `AlwaysOnTop`,
`ResetOnSpawn` off), and `mount(nil)` puts it back. Taps, scrolling, text boxes and the HonkGram
stills (ViewportFrames render in a PlayerGui SurfaceGui) come along.

- **Same picture as the flat phone.** The handset sits on a plane square to the view and is sized so
  its screen covers exactly the screen rect the 2D phone covers (`frameRect`, which measures an
  invisible `PhoneSlot` stand-in in the phone's corner while the UI is on the handset; the ride card
  still lifts it). So text reads as before. A phone twice as near and half as big looks the same, so
  the distance is picked for input: SurfaceGui taps are raycast from the camera and your car's parts
  that first person hides are still there, so it's held at `Distance` (0.7 studs, nearer than the
  windscreen), and check rays from the eyes to the screen move it nearer when something's in the way
  (down to `MinDistance`; the near plane is 0.1 to 0.5 studs by platform). The hand is laid out at the
  same scale (`layoutHand`'s `scale`), so it looks as before too.
- **Motion.** Placed with the hand at `Camera + 4`, after EffectsController's shakes, so it stays put on
  screen. It rises and lowers with the hand (`Hand.BlendIn` / `RaiseDrop`), leans back toward your face
  (`Tilt`) and sways a little out of turns and over bumps (`SwayPerYaw`, `BumpKick`); the camera never
  moves for it. Closing lowers it with a dark screen.
- **The flat phone stays when a SurfaceGui would be worse.** For the whole device (nothing 3D is
  built, the hand is exactly as before): `PhoneModel.Enabled = false`, VR, touch screens unless
  `OnTouch` (small taps, and Roblox's open bug where a SurfaceGui text box shows floating text on
  mobile), or after an error in HeldPhone (one `[RoadRage]` warning). For the moment (the handset
  stays in the hand, turned square to the view so its outline matches, and the flat UI is drawn over
  it in the same spot; `PoseRate`): a gamepad (opened with LB,
  the last input was a gamepad, or the selection is in the phone: gamepad selection doesn't move into
  SurfaceGuis), a screen in `FlatScreens` (Texts, until a TextChannelWindow moved into a SurfaceGui is
  checked in Studio), anything in EffectsController's `RoadRageFx` overlay over the phone (`effect`:
  Mud, Splash, Brights, flashes; every ScreenGui draws above a SurfaceGui, while the flat phone at
  DisplayOrder 6 draws above the overlay at 5), a phone narrower than `MinScreenPixels` on screen, and
  the check rays blocked even at `MinDistance`. Going flat, the handset turns square at once (no rolled
  corners round the flat UI); coming back, its tilt eases in. A passing reason holds it flat for
  `FlatHoldSeconds`, and the UI never moves while one of its text boxes has focus, except for an
  effect, which moves it and gives the box its focus back. The reason is the SurfaceGui's `FlatBecause` attribute, and
  the part a check ray hit is `BlockedBy`. Third person keeps the flat phone exactly as before.
- Your avatar's phone that other players see uses the same colours (`Config.DriverAvatar.PhoneColor` /
  `ScreenColor` read `PhoneModel.BodyColor` / `ScreenColor`). Other players' phones never show
  anyone's real UI.

**Studio checks for the phone in your hand:** the screen lands on the 2D phone's spot at every window
size (and the ride card lift); taps on icons, the Feed (scroll with the wheel), reactions, Comments
and the caption box (click it, type, Enter); a HonkGram still and the Camera app's viewfinder draw on
the handset; `FlatBecause` stays empty in a few bodies (part-built and mesh; if it says `blocked`,
`BlockedBy` names the part: maybe your own character, which first person only hides); a flip or shake
doesn't move the phone off its spot and the FOV punch doesn't resize it; Texts goes flat and comes
back; LB opens it flat; frame time with the Feed open (a SurfaceGui redraws its whole canvas when
anything in it changes, so the news ticker and live viewfinder cost more than on a ScreenGui); no
HUD piece draws over it (every ScreenGui draws above a SurfaceGui); Mud or a 💦 Splash while it's up
(also while typing a comment) sends it flat with the typing kept, and it goes back on the handset a
second after; at night and during Brights, whether the night grade or bloom tints the handset UI
(`AlwaysOnTop` doesn't opt out of Lighting's post effects as far as we know); a respawn with the phone open
leaves the phone working; `PhoneModel.Enabled = false` gives back the old look exactly.

**Drivers you can see (2026-12-04, not yet run in Studio).** Landon: "put the player model in the
car with one hand on the wheel and one on the phone", seen by everyone. `DriverAvatarController`
builds, on each device, a local copy of every nearby player's avatar (the host keeps the real one
hidden for voice) and seats it in their car: both hands on the wheel, or, while that player's phone
is open, the left hand holding a small phone (black body, glowing screen; `PhoneHand`), the right on
top of the wheel and the head tipped down. The phone tells the server it's up or down with PhoneAction `"up"`
(a boolean; its own rate limit); PhoneService sets the Player attribute `PhoneUp`, only while the
player has a car and isn't in the lobby, and drops it if the phone stops refreshing it. Passengers sit
in the cabin slot of their RideService seat (front passenger mirrors the driver, rear riders sit
behind under the roof: `CarCabin.seatEye`, since the Seats themselves are only placed to spread
voices), hands in the lap. The wheel other drivers hold is placed from their own shoulders and arm
length, so the hands reach the rim at any scale; the phone is sized from the head. Copies carry no
sound (Audio API instances and Wires are stripped too, or a cloned Wire would replay the real mic),
and a copy made before the avatar's appearance loaded is made again once it loads. The car-measuring code moved from FirstPersonController
into `Controllers/CarCabin` (same numbers, same behaviour) so the avatar's eyes are exactly where first
person's camera is; `Model:ScaleTo` fits the avatar under the roof. Cars with a visible avatar get
see-through glass on each device (`Config.DriverAvatar.GlassSeeThrough`), left alone on the car first
person looks from while it's busy (`FirstPerson.isBusy()`). Your own copy shows in the chase camera;
in first person its head (and, with the phone open, its left arm) isn't drawn, and its right hand goes
on the cockpit wheel (`FirstPerson.wheel()`), the copy sliding forward when its scaled arm can't
reach that fixed wheel (`FirstPersonMaxShift`). Numbers: `Config.DriverAvatar`.

**The V toggle is still to build**, and it reuses the same controller: call
`FirstPersonController.request("toggle", on)` from a V key / touch button / gamepad binding.
Reasons are a set (the phone holds `"phone"`), so first person shows while either holds it and
closing the phone doesn't drop a player out of a view they toggled on. Look-around (mouse drag /
right stick) would go in the controller's head rotation (`lookYaw`), limited by new `Config.FirstPerson`
numbers.

How the cameras work today, so you don't fight them:

- The host script `StarterPlayerScripts.RoadRageClient` owns the chase camera. It binds
  `RageChaseCamera` at `Enum.RenderPriority.Camera.Value + 1`, sets `CameraType = Scriptable` and
  writes `CFrame` / `FieldOfView` every frame. Its C key toggles near/far chase. Passengers: it
  follows the car of the player in their `RideIn` attribute.
- `EffectsController` adds shake and FOV punches at `Camera + 3` (after first person) and undoes them at `Camera - 1`.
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

**The rule that defines it: no driving penalty.** Holding the phone never changes handling, speed
or input. (Since 2026-12-04 the camera does move: into first person while the phone is open, a view
only. See section 1.) The only cost is split attention, so a skilled player can steer through the
stop-and-go while filming the guy beside them. That's the skill, and that's the clip.

**The clip (pillar 4):** you pull the phone up, frame the rival in the next lane mid-rage, snap it,
post it, and three people in the jam like it before the traffic moves.

Suggested files: `src/client/Controllers/PhoneController.luau` plus `Controllers/Phone/<App>.luau`
per app, `src/server/Services/PhoneService.luau`, `src/shared/PhoneCatalog.luau` (the apps, caption
templates and emoji replies), `Config.Phone`, one remote pair `PhoneAction` / `PhoneEvent` carrying `(action, arg)`.

The phone UI sits in a corner (bottom-left of the screen is free on most layouts; check `UI.Hud`)
and never covers the road ahead. One button or key (for example P / up on the d-pad) opens it.

### Apps (build in roughly this order)

| App | What it does | Pillar |
|---|---|---|
| 📷 Camera / selfie | Take a photo of the jam, flip to selfie. Ends in a post. | 4, 2 |
| 📰 Feed | The phone's social media and its most important app: auto-drafted moments, NPC accounts, reactions, followers, trending. See "The Feed" below. | 2, 4, 1, 3 |
| 🗺️ Map | Where you are on the main road, nearby players, the open exits. Read only. | 1 |
| 📻 Radio | Pick a station. Local only. Roblox-made or our own audio only. | 4 |
| 🏆 Garage | Your collection at a glance; opens the existing GarageView. | return loop |
| ⭐ Rate a driver | Rate the player you just sat next to (thumbs up / honk). Feeds the frenemy loop. | 2, 3 |
| 🚗 Ride invite | From a contact: "ride with me" (calls into RideService, same rules as the lobby's invite). A game notice, not a chat message. | 2 |
| 💬 Texts / contacts | Private chats with people you've met (jam neighbours, your party, your ride, a comment's writer), as real chat on TextChatService. **Built 2026-12-04**: see "Texts" below. | 2, 5 |
| 📞 Calls | Voice call a contact anywhere on the map: you hear each other as if you were in the next lane. **Build last, after Texts.** | 2 |
| 🕹️ Arcade | Skill games (Car Stacker, Fast Lane) whose score pays 🔩 Bolts up to a daily cap. **Built 2026-12-10**: see "Arcade" below. Never a bet. | 5, 4 |

Texts and Calls come last because they are the only apps that are chat under Roblox's rules, so
they carry age checks and per-pair permission checks. Everything above them works for every player.

### 📷 Camera (built 2026-12-04)

Files: `Config.PhoneCamera`, `src/shared/PhoneSnap.luau`, `src/server/Services/PhoneCamera.luau`
(PhoneService's `"snap"` action), `src/client/Controllers/Phone/Camera.luau`, `Phone/SnapText.luau`.

- **A snap is a HonkGram post of kind `"snap"`, rebuilt from game data like every post.** The phone
  sends only ids (`{ m = "back" | "selfie", a = aim, z = zoom, f = filter }`); the server measures the
  cars around the player's car (players' cars, NPC traffic), keeps the ones inside the zoom's frame
  and range, and stores them in `post.x.snap` (camera from / to and each car's spot on the stage).
  `PhoneCatalog.stageFor` turns that into a Stage, so `Phone/Stage` draws it with no special code.
  Nothing on a player's screen is captured or sent.
- **The viewfinder** runs the same `PhoneSnap.capture` on the phone, from what it can see, every
  `PreviewSeconds` with fewer full cars. It's a preview: the server's numbers win.
- **Text.** The snap comes back as the player's own draft (`PhoneService.offer(..., own = true)`:
  no draft gap, lives `DraftSeconds`, auto-drafts don't replace it) and the Feed opens it with the
  caption box ready (never focused). The words are the existing typed caption (filter, one a
  minute, `CanUsersChatAsync` per pair), and on a snap they're drawn on the photo (`Phone/SnapText`)
  instead of in the box under it. That is the one place a player's words go in a picture, and only
  the filtered copy each viewer was sent.
- **Captions** are the game narrating (`PhoneSnap.Moment`) and never use `{them}`: other players in
  the shot are actors, so they're tagged, notified and can untag, like every post.

### 🕹️ Arcade (built 2026-12-10)

Files: `Config.Arcade`, `src/shared/ArcadeGames.luau` (the rules, run by phone AND server),
`src/server/Services/ArcadeService.luau`, `src/client/Controllers/Phone/Arcade.luau`, remote `Arcade`.

- **Why skill games and not gambling.** Landon first asked for a phone app to gamble Bolts. Roblox's
  rules forbid it whatever the currency: the creator docs' content maturity page says the Community
  Standards "prohibit playable gambling content, including simulated gambling" (examples: "betting,
  wagering, or casino-style mechanics", "interactive slot machines"), and the Community Standards
  "prohibit both simulated and actual gambling activities" (both read 2026-12-10). So he chose skill
  games. Every play is free: no entry fee, nothing staked, no random prize, no slot or casino look.
  The Bolts come from the score alone. Keep it that way, and don't add a "pay to play" or "double
  or nothing" button, even with play money.
- **The games.** 🏗️ Car Stacker: a car slides over the stack, tap to drop it; overhang is chopped off,
  a miss ends the run, a drop within `Perfect` units lands square, three perfects in a row start
  widening the car again, and it speeds up every level. 🏎️ Fast Lane: three lanes of oncoming traffic,
  tap the left or right half to change lane, grab 🔩 for 3 points, one hit ends it, faster every 4 s.
  Both cap a round at 90 s. The layout is random per round but never impossible: Fast Lane never
  blocks all three lanes, and a row that blocks two lanes always leaves its gap next to a lane the
  row before left open (checked over 3,000 seeds in a JavaScript copy of the rules).
- **The server decides the score.** "start" gets a seed from the server; the phone plays the round
  with `ArcadeGames` at 30 ticks a second and records each tap with its tick; "finish" sends the
  taps, and the server replays the round from the seed and pays from its own score. That's why the
  rules are whole numbers and use their own xorshift random numbers (never `Random` or `math.sin`):
  every device must get exactly the same result. A round can't arrive sooner than its length in
  real time (minus `LateSlack`), can't be scored twice, and expires after `ExpireAfter`. If the phone's
  score and the replay ever differ, the server logs `[RoadRage] Arcade: ... phone scored ...` once per
  player: that is a desync bug in the rules, not a cheat.
- **Pay.** `BoltsPerPoint` per game (Stacker 3, Fast Lane 1.5), at most `MaxBolts` (150) a round and
  `DailyBolts` (2,000) a day per player (`profile.arcade`, resets 00:00 UTC), paid through
  `DataService.earnBolts` (VIP doubles it, like jam pay). A bot that plays perfectly from the seed
  still gets only that. With Bolts off it keeps scores and pays nothing (never cash).
- **On screen.** The menu shows today's Bolts against the cap, each game's card with your best and the
  server's best (👑, display names only, in memory), and PLAY. A countdown, then the game; the whole
  area under the top bar is the tap button. Back, another app, the home bar or closing the phone ends
  the run and sends it as it stands (the result comes back as a toast). A tap counts when the mouse
  button or finger goes down (not on release), Car Stacker draws the sliding car exactly where a drop
  lands, and in first person the game is drawn flat over the handset (`FlatScreens.Arcade`) so a tap
  never crosses a re-mount. No driving penalty: no keys, no mouse capture, no handling change.

### The Feed (the most important app)

The Feed is what keeps players opening the phone. Put the most work here: it must work well, be
funny, and bring players back. Working name: *HonkGram* (Landon picks the final one).

**The principle: posts write themselves.** Most players will never compose a post, so the game
notices the funny moments and hands them over ready to post.

Where posts come from:

- **Auto-drafts (the main source).** When something happens to you (water-ballooned, launched by
  Rage Mode, brake-checked, sabotaged, a cyclist knocked over, stuck behind the UFO or the parade),
  the phone buzzes: "📸 Post this?" One tap posts it. Ignored drafts expire.
- **Your own snaps** from the Camera app.
- **NPC accounts.** The `DriverPersonalities` cast posts too, in character: the Sunday Driver posts
  "lovely day for a drive 🌞" while blocking your lane, the Brake Checker brags about you. The feed is
  never empty on a quiet server, and traffic stays the villain on social media too (pillar 1).

What a post is:

- A **moment rebuilt from game data**: who, which cars, where, what happened. Version 1 shows a
  staged still of the cars in a ViewportFrame; later, a 3-5 second replay of their recorded positions.
- A **caption the game writes** from catalog templates, with many variations per kind of moment so
  the jokes don't repeat, plus game hashtags (#LaneChangeCrimes). The captions are where the comedy
  lives: write lots of them.
- Optionally, **the author's own typed caption** beside the game's (since 2026-12-04, see "Typed
  text" below). The game caption never changes; the typed one is drawn apart from it, under the
  author's name.

What keeps players coming back:

- **Reactions:** ❤️ 😂 😡 🤡, taps only, so they work for every player, including those who can't
  type.
- **Comments:** flat typed comments on a post, for accounts Roblox lets chat (see "Typed text").
- **Followers** that persist between sessions, shown on your profile and as a small badge over your
  car. The rival beside you has 400 followers and you have 12 (pillar 2).
- **Going viral:** the top post of the hour goes up on the roadside billboards for everyone. That's
  the 10-second clip (pillar 4). The billboards are built by WorldBuilder, which is off limits during
  the world rebuild: draw it from phone code or ask Landon.
- **Notifications:** "Jake 😂'd your post", "You're trending 🔥".
- **Rewards:** feed challenges count toward free crates ("get 10 likes", "post a sabotage") through
  `GarageService.addStat`.
- **Revenge:** a post of someone sabotaging you carries a "😤 Revenge" button that uses the free
  revenge SabotageService already gives (pillar 3).

Safety: the game caption is game-written, so posts, reactions and notifications need no chat
permission. Typed captions and comments follow the "Typed text" rules below. Anyone can untag
themselves from a post about them, reactions and posts are rate-limited, and nothing ranks a named
player in a mean way. Persisted followers need a DataStore decision with Landon.

#### Typed text: your own caption and comments (2026-12-04)

Landon approved player-written text in HonkGram on 2026-12-04, in two forms only: an optional typed
caption on your own post (✏️ on the draft card, or "✏️ Add caption" on your post for
`Config.Phone.Text.CaptionEditSeconds` after posting) and flat comments on any post you can see
("💬 N comments" opens a sheet inside the phone). Roblox's chat guidelines
(create.roblox.com/docs/chat/guidelines) allow "comments or bulletin boards" outside
TextChatService as **player-editable text**, which must not become a substitute for chat. So:

- **No conversation features in comments.** No replies, threads, quoting, comment-on-a-comment,
  @mentions, "reply to X" or text addressed to one player inside HonkGram: Roblox's guidelines say
  "Don't let comments support a reply feature", because replies are chat. NPCs never answer
  comments. Conversation happens in the Texts app, which is real chat on TextChatService: a
  comment's "↩️ Text" opens a private chat (DM) with its writer there (see "Texts" below).
- **One submission a minute per player, on the server** (`Config.Phone.Text.Gap = 60`), one gate
  shared by captions and comments (`PhoneService` `textReadyAt`, spent before anything yields).
  A send that didn't go out (filter or permission failure) costs `Text.Retry` (5 s) instead.
  Clearing your caption or removing a comment is free. The phone's countdown is only a hint. On
  top: one comment per player per post (`CommentsEach`), at most `MaxComments` per post (more are
  refused, never evicted), and the PhoneAction RateLimiter.
- **Filtered on the server only**: `TextService:FilterStringAsync(text, writer, PublicChat)` then
  `GetNonChatStringForBroadcastAsync` (the feed is seen by the whole server), one call per
  submission after the player presses send, inside pcall and never retried (it retries internally)
  (`Util/TextFilter`). Any failure publishes nothing,
  with no Studio fallback. Only the filtered string is kept or sent, to anyone (the author's own
  card included; the box empties on send). Text is cleaned first: valid UTF-8, control and
  invisible characters removed, trimmed, `CaptionMax` 80 / `CommentMax` 100 characters.
- **Chat permission.** Only writers for whom `TextChatService:CanUserChatAsync` is true can submit
  (JamService's cache, the same one quick chat uses); everyone else sees "Typing is off for your
  account. Reactions still work 😂" instead of the box. A viewer gets a piece of text only if
  `CanUsersChatAsync(writer, viewer)` is true (cached per pair; an unknown pair gets it a moment
  later), so typed text never crosses an age-group or parental-control line that chat wouldn't.
- **Blocks, tune out, hiding.** Text by someone you blocked or tuned out never shows (server and
  phone both), and someone who blocked or tuned you out can't be commented at. A commenter can
  remove their comment; the post's author, and anyone the post names (or named before they
  untagged), can remove any comment on it; anyone can hide a comment on their own phone (🙈) or
  block its writer (🚫, Roblox's block prompt). Roblox offers no API to open its report flow from
  a game, so the sheet points to the Roblox menu's Report. Untagging clears the author's typed
  caption and closes it for good (it might name you). The sheet says why you can't comment
  (already did, full, shut out) instead of offering a box the server would refuse, and a refused
  send never locks the boxes: the phone waits for the server's real countdown.
- **Never in the picture, the popup or a banner.** Typed text is drawn only under the card and in
  the comments sheet, always escaped (RichText). Formats, picture text, the closed-phone draft
  popup and notification banners never carry it: "💬 Jake commented on your post" names the
  writer, never the words, and goes only to an author Roblox lets see that comment (the same
  per-pair check as the text).
- **Lives in memory only**, with its post (`MaxPosts`), and leaves with its writer (their comments
  go from every post when they leave). Nothing is saved to a DataStore.
- **Typing and driving.** While a box has focus the phone binds W A S D and the arrows above the
  host's driving keys (priority 3001) and sinks them, so new presses go into the box, and a key
  held as typing starts should get a Cancel (unverified: if it doesn't, that key can read "held"
  in the host and the car keeps going while you type, so the strip under the box then says
  "Car still going? Press Enter, then tap W" rather than promising the keys are paused); the box lets go on Enter, a tap away, `TypeIdleSeconds` without a
  keystroke, or the phone closing, and a toast says "Tap W to take the wheel back" if a driving
  key was held when typing started (the host may then read that key wrong until it's tapped). Boxes open only on an explicit tap or click (never on
  their own) and sit at the top of the sheet, away from a phone's keyboard. Whether CAS really
  hands the host's binding a Cancel is undocumented: check it in Studio. The proper fix is one
  line in the host's `RoadRageClient` (`UIS.TextBoxFocused:Connect(function() table.clear(keys)
  end)`), for Landon to paste.

#### Texts: private chats on TextChatService (2026-12-04)

Landon approved player messages on 2026-12-04. Typed captions and flat comments (above) are
player-editable text; private messages are chat, so they follow the chat rules instead
(create.roblox.com/docs/chat/guidelines and /chat/platform-integrated-chat):

- **Roblox owns the messages.** `Services/TextsService` makes one private `TextChannel` per pair
  (`RRText_<lowId>_<highId>` under `TextChatService.RoadRageTexts`; names must be unique) and adds
  both players with `AddUserAsync`. Messages never touch our remotes, `Util/TextFilter` or server
  memory; nothing reads `TextChatMessage.Text`, calls `SendAsync` or stores a DM. Roblox filters
  each message for each recipient, applies blocks and parental controls, and handles muting,
  reporting and (later) history.
- **Roblox draws them, in the phone.** Platform-integrated chat (opt-in now, every game opted in
  from February 2027, required from May 2027) hides message text from game code and stops custom
  UIs drawing it. So an open chat is a `TextChannelWindow` (Roblox's own GuiObject, input bar
  included) inside the phone, one per chat, shown and hidden by `Controllers/Phone/Texts`. Our UI
  is only the frame: the contact list, unread counts (from `TextChatService.MessageReceived`: who
  and which channel, never the words), the header, 🚫 Block and a pointer to Roblox's Report. A
  device that can't make a `TextChannelWindow` says the chat is in Roblox's chat window, where
  custom channels also show by default, and while that chat is on screen in the open phone it
  points Roblox's chat bar (`ChatInputBarConfiguration.TargetTextChannel`) at the chat, and back
  where it was when the chat leaves the screen, so a reply can't land in public chat by mistake.
- **Before a chat opens** (PhoneAction `textsOpen`, `Config.Phone.Texts.OpensPerMinute` plus the
  PhoneAction limiter): the pair met this session (jam neighbours within voice range, the same
  car, the same party, or "↩️ Text" on a comment the other really wrote), neither is in the party
  lobby unless they're in the same party, the requester hasn't blocked or tuned out the other,
  `CanUserChatAsync` is true for both (JamService's cache) and `CanUsersDirectChatAsync(requester,
  { other })` says yes (cached `DirectCacheSeconds`; a failed call refuses live and allows in
  Studio, like JamService). Then `SetDirectChatRequester(requester)` before anyone is added; a nil
  `AddUserAsync` (chat off) means no chat. Never trust a client's UserId: it must be a player in
  the server the requester has met.
- **While it's open**, every `CheckSeconds` (and per message through `ShouldDeliverCallback`
  where the engine allows it): a player who blocks or tunes out the other, or goes into the lobby
  away from them, is taken out of the channel. Only their own phone hears about it; a tune out is
  never announced to the muted player. After a block or tune out you're back only when one of you
  opens the chat again; after the lobby you're put back on your own once you leave it (while the
  other is still in the chat). Leaving closes your chats; more than `MaxThreads` closes your oldest.
- **Comment replies are DMs.** The guidelines forbid a reply feature on comments. A public
  channel per comment thread would be group chat between strangers that can't be marked as
  direct chat, and it would vanish while the comments stay. So comments stay flat and "↩️ Text"
  on someone's comment opens a private chat with them.
- **No chat, no problem.** Players Roblox doesn't let chat see why on the Texts screen and keep
  everything else; contacts who can't be texted say so.
- **Typing and driving.** The window's input bar is Roblox's, so its focus can't be watched like
  our text boxes. While a chat is open on a keyboard device, Composer's typing guard
  (`Composer.holdDriving`) takes W A S D and the arrows above the host's driving keys until you go
  back or close the phone (`HoldKeysInChat`). The host-side fix in "Typed text" above covers
  this too.
- **Settings only Studio can change** (ask Landon): `ChatWindowConfiguration.TextChannelDisplayMode
  = DefaultTextChannels` keeps DMs out of the default chat window (scripts can't set it; leaving it
  shows them in both, which is still compliant, but a player who sees a DM there and answers in
  Roblox's chat bar sends that answer to the public channel, so DefaultTextChannels is recommended); turning on `PlatformIntegratedChat` to test now;
  whether the default `/whisper` command (`CreateDefaultCommands`) should stay.

Build it in steps: (1) phone shell, Feed with auto-drafts, NPC accounts, reactions and notifications
in one server; (2) replays; (3) followers and rewards; (4) trending billboards and revenge.

#### Looks: making the feed varied

A feed of the same moments drawn the same way gets boring fast, so every post carries a **look**
the server picks (`PhoneService.pickLook`) and stores as `post.look = { f, s, t, c, w }`:

- **Format** (`f`, `PhoneCatalog.Formats`, drawn by `Controllers/Phone/Formats`): *photo* (the
  staged still with stickers and a comic sound word), *meme* (impact text top and bottom), *news*
  (BREAKING tab, headline, location and a scrolling ticker of traffic news), *split* (a drawn
  EXPECTATION beside the REALITY still), *honker* (a text post: the caption is the post, written by the Feed at
  reading size, no picture) and *quote* (the caption as an inspirational quote card on the NPC's
  colour, as tall as its words, no picture either; `Formats.quoteCard`). Weights per kind of post are
  in `PhoneCatalog.Looks`; a format is dropped when its content is missing (no memes, headlines or
  expectations for that moment, or a caption longer than `Config.Phone.CardTextMax` for the cards).
- **Shot** (`s`, `PhoneCatalog.Shots`): classic, Dutch tilt, low hero, telephoto, zoom, side, drone,
  dashcam, plus NPC signature shots (the Brake Checker's reverse camera, the truck's cab, the bus
  window) from `PhoneCatalog.NpcLooks`.
- **Filter** (`t`): none, VHS, instant camera, CCTV, 1987, night vision (only at night or with the UFO).
- **Set** (`c`): open road, sound walls, overpass, bridge, downtown, from where the player was
  (`RoadNetwork.featureAt`) or weighted for NPC posts. **Weather** (`w`) is stamped from the live
  weather when the post is made.

Rules: everything a phone draws comes from `post.look`, `post.seed` and `post.at`
(`PhoneCatalog.roll`, never `Random`), so every phone draws the same picture, and posts without a
look still draw (`PhoneCatalog.resolveLook` falls back on the seed). Picture text (memes, headlines,
the ticker, the gantry sign) is seen by everyone and never uses `{me}` or `{them}`: the joke is on
NPCs, traffic and the app (`PhoneCatalog.check()` enforces it). Names only reach the honker and quote
posts through the post's own caption, which is masked per viewer; under a quote card the Feed shows
only the hashtags. Since 2026-12-11 those two formats are text, never a still (they were scaled into
the picture's rectangle at 7 to 10 pixels, which Landon called "impossible to read"): the Feed's
text sizes are its `TYPE` table and nothing is under 11. On phones the picture is full width with the caption on a shade over its bottom
(`Config.Phone.CompactStillRatio`, `CompactShade`, `CompactCaptionSize`) and a tap shows the whole
caption; computers put the caption above the picture, and a player's picture has its 📍 place
under their name. The open phone is held close: on computers it is drawn `Config.Phone.HoldZoom`
(1.3) times its design size (2026-12-12, Landon: "hold their phone closer to their face"), and the
handset and hand in first person follow because they cover `Phone.frameRect`. Not in this step: moving stills, carousels, selfie
insets, the GPS card and sponsored posts.

### Platform rules (non-negotiable)

- **Photos.** Roblox's `CaptureService` saves captures to the player's own device and gallery, and
  can prompt the player to share them. Don't plan on showing one player's real screenshot to other
  players inside the game: check create.roblox.com/docs/reference/engine/classes/CaptureService first.
  The safe design: a feed post is a **moment rebuilt from game data** (who, which car, where, what
  happened, a caption the game writes from catalog templates such as "📸 <name> vs the brake
  checker", maybe a ViewportFrame staging of the cars) that every client
  draws itself, while the real capture stays on the player's device for sharing outside Roblox.
- **The game caption is written by the game, never by players.** It describes what happened (a
  game statement, like a kill feed), so every player sees it and it needs no chat permission. A
  player's own words are only ever the typed caption and comments above: player-editable text,
  filtered, one submission a minute per player on the server, no replies, gated on Roblox's chat
  permission. Faster or two-way text would be chat and must use TextChatService.
- **No new preset lines.** Roblox allows at most 12 presets in the whole game and jam quick chat
  (`QuickChat.luau`) already uses 10. The phone adds none: Texts and comments are typed, game
  captions are game-written.
- **Texts are typed, and they are chat.** Roblox counts phones and messaging UIs as chat, so Texts
  run on `TextChatService`: one private `TextChannel` per pair, made by the server, and Roblox
  delivers, filters (per recipient) and draws every message in a `TextChannelWindow` inside the
  phone. Before a chat opens, the server checks the pair with
  `TextChatService:CanUsersDirectChatAsync` (age check, age groups, blocks, privacy settings) and
  marks the channel with `SetDirectChatRequester`. A pair that can't chat still gets the contact,
  honks, emotes and HonkGram reactions, but no words. The details are in "Texts" below. Check the
  current chat guidelines (create.roblox.com/docs/chat/guidelines) before changing it; Roblox
  changes these rules often.
- **Calls use Roblox voice chat, never our own audio.** A call connects two players' existing voice
  chat streams with the Audio API (each caller's `AudioDeviceInput` wired to an emitter only the other
  can hear, the same kind of routing the jam already uses for window muffling and lobby voice). Both
  players need voice chat enabled (`VoiceChatService:IsVoiceEnabledForUserIdAsync`) and must be
  allowed to chat (`CanUsersDirectChatAsync`); either can hang up, and blocks end a call. Nothing is
  recorded, stored, sent through our remotes or played back later. A player without voice sees the
  call button greyed out with "Text instead". Calling is a deliberate change to the old "no audio"
  rule below: get Landon's sign-off in the Calls PR, and run the `roblox-compliance` subagent on it.
- **Rate limits on the server** for everything: posts, likes, texts, ratings, invites, calls. Clamp text
  length. Validate that the target is a real player in the server and, where it matters, really nearby.
- **No recorded audio.** The phone never records, stores, sends through our remotes or plays back a
  player's voice. Calls are the only voice feature, and they only route Roblox's live voice chat
  (above). The radio plays only audio we own or Roblox-made audio.
- **Fun without voice (pillar 5).** Every phone feature except Calls is text, taps and emoji, and
  Calls always have Texts (or emoji, for pairs who can't chat) as the non-voice equivalent.
- **Ratings can't be a griefing tool.** Show a player only aggregate, positive-leaning results
  ("12 drivers rated you a legend"), cap how often one player can rate another, and never shame or
  rank a named player publicly.
- **Keep it out of the network where you can.** Radio, map and garage are local. Only posts, likes,
  texts, ratings, invites and call setup (ring, answer, hang up) go through PhoneService.

### Out of scope for now

Paid phone items, camera filters for Robux, and anything that changes driving. Talk to Landon about
monetization first (`docs/MONETIZATION.md`).
