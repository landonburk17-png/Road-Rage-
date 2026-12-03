# Viral Playbook

**Thesis: the product is the clip.** Roblox players discover games through the home page algorithm *and* through TikTok/Shorts. Both reward the same thing: moments that make people react. Every system in this game should reliably produce a 5-15 second moment with a **setup → escalation → payoff**.

> Example: you're 50 studs from the exit, in first place... 🔀 *"Alex used CAR SWAP"* ...you're suddenly in 6th behind a Truck Wall while Alex clocks in. Screaming follows.

## 1. The clip engine (in-game)

### Moments that already exist
| Moment | Why it lands |
|---|---|
| 🔀 Car Swap right before the finish | A reversal of fortune with a named villain |
| ↩️ Insurance reflects a sabotage | Uno-reverse justice; the attacker eats it |
| 🤬 Rage Mode launching NPC cars into the sky | Catharsis plus physics comedy |
| 🚂 Freight Train when everyone's bunched up | Shared suffering; the whole lobby screams together |
| 🚛 Truck Wall across every lane | "Are you KIDDING me" |
| 😈 Getting brake-checked by an NPC | Relatable real-world rage |
| 🤡 Clown Horn during a serious moment | Humiliation comedy |

### Build next (highest leverage first)
1. **Share prompts at peak moments.** After a reflect, a Car Swap, or a PB, use `CaptureService` (screenshot, or video capture via `StartVideoCaptureAsync` where available) and `PromptShareCapture`. Shared captures carry an **invite link to your experience**, so every share is a free ad. Check the current API on create.roblox.com first; it has changed over time.
2. **Instant replay banner.** When you get sabotaged, show "REPLAY?" for 3 s with the attacker's name. That's the moment people hit record.
3. **Window-to-window rage cam.** When two players are side by side, offer a split view of the other driver's avatar. Roblox avatars can mirror real facial expressions with camera input (opt-in), so you get **real rage faces through the windshield.** Content gold.
4. **Server-wide "THE TRAIN IS COMING" countdowns.** Shared anticipation is a magnet for streamers.
5. **Leaderboard boards in the world:** "Most Sabotaged Today," "Most Chat Partners," "Loudest Rager." Getting on a board is a reason to post.

## 2. What the Roblox algorithm rewards

Roblox's recommendations lean on engagement signals. In practice that means:
- **Play-through (did they stay past the first minutes?)** → the first 60 seconds in `GAME_DESIGN.md#first-time-user-experience`: in a car within 10 s, first honk within 30 s, first sabotage within 60 s (free starter tokens) and a first jam pay toast within the first minute.
- **Session length and return rate** → "one more run" loops, daily rewards (built), rivals, weekly events.
- **Playing with friends** → a social game like this should push invites hard:
  - `SocialService:PromptGameInvite` button: **"Invite a friend to sabotage 😈"** (the shop already says this when the server is empty).
  - Party bonus: +25% cash when commuting with a friend, plus a free Grandma Convoy token to use *on that friend*.
- **Spending** → the fair monetization in `MONETIZATION.md` (cheap impulse items, everything earnable).

**Measure it.** Instrument funnel events with `AnalyticsService` (the Roblox Studio MCP has an `rbx-instrument-analytics` skill): joined → got in a car → joined the jam → first honk → first chat partner → first sabotage → first jam pay → stayed 10 minutes. Fix the biggest drop first.

## 3. Your Creator Hub storefront
- **Icon:** one huge angry face behind a steering wheel, red and yellow, readable at 50px.
- **Thumbnails:** chaos plus faces plus big text ("TRAFFIC MADE ME RAGE", "SABOTAGE YOUR FRIENDS"). Use Creator Hub's thumbnail **A/B testing / experiments** instead of guessing. Use video thumbnails if available.
- **Title format:** `[🚂 TRAINS] Rush Hour Rage 🚗💢`, with the update tag changed every update.
- **Description:** what you do in one line, the update log, and the keywords players actually search: *driving, traffic, car, rage, sabotage, troll, race, voice chat*.
- **Communities (groups):** a small in-game perk for joining (exclusive horn), plus update pings.

## 4. Live ops: give people a reason to come back *today*
- **Weekly updates.** Ship something visible every week: a new NPC, a new sabotage, a new map. Put it in the title tag.
- **Scheduled "MEGA RUSH HOUR"** (e.g. Saturdays): traffic x2, double cash, an exclusive horn. Create it as a Roblox **Experience Event** so players can RSVP and get notified.
- **"Admin Rush Hour" live events.** Devs join and trigger chaos across *all* servers through `MessagingService`: meteor showers of traffic cones, everyone's horn becomes a goat, 50 Truck Walls at once. Live "admin abuse" events were among the biggest concurrency spikes of 2025's top Roblox games. Build a dev-only command panel for this early.
- **Experience notifications (opt-in):** "🚗 Your jam buddy Alex is online." "🚂 Mega Rush Hour starts in 10 minutes."
- **Limited-time maps:** Snow Day, School Zone, Monster Truck Monday.

## 5. Off-platform (TikTok / YouTube Shorts)
- **Formats that fit this game:**
  - "POV: you're late for work on Roblox"
  - "I spent 10,000 Robux sabotaging my best friend"
  - "Roblox traffic is a war crime" (rage compilation)
  - Uno-reverse reflect reactions
  - "Every type of driver on the highway" (the NPC cast IS a meme format)
- **Cadence:** your team records its own sessions and posts 1-3 short clips a day. Hook in the first second; caption every clip.
- **Creators:** private early-access servers, a custom horn with their name on it, and a "Creator Rush Hour" collab event. Small and mid-size Roblox YouTubers say yes far more often than big ones.
- **Voice clips and privacy:** only post voice from your own team or creators who agree. Blur other players' usernames.
- **It pays you back:** Roblox's **Creator Rewards** program (audience expansion) pays a share of spending by *new or returning* users your experience brings to the platform. Off-platform growth earns you money. Check the current terms in Creator Hub.

## 6. Paid acquisition (later)
Roblox Ads Manager (sponsored experiences / search ads) works best **after** your day-1 retention is good. Paying for traffic into a game that loses players in minute one burns money. Fix the first-time experience first, then test small budgets against thumbnail variants.

## 7. Safety is a growth feature
A game built on rage *and* voice gets watched closely. Getting moderated or delisted kills virality overnight.
- Loading screen tip: **"Rage at the traffic, not the people."**
- Every rage mechanic targets *situations* (traffic, sabotage), never insults.
- Easy mute and report (Roblox provides these; don't hide them).
- No features that reward harassment. Sabotage caps per target are already built.
- Keep it PG: cartoon physics, no gore, nothing crude in NPC labels.

## 8. Name ideas
*Rush Hour Rage* · *HONK!* · *Gridlock* · *Bumper to Bumper* · *Late For Work* · *Merge Wars* · *Road Rage Simulator* · *Sunday Drivers*. Search Roblox for each one; avoid names that are already big games.
