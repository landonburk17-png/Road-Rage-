# The car economy

Landon, 2026-12-06: "an economy similar to CSGO but for the cars", plus a trade-up contract. Cars stop being a checklist and become things with a value: two copies of the same car can be worth different amounts, and they can be traded up, traded and sold.

**Pillars:** *Every rival is a frenemy* (the Factory Fresh Signature beside you is the one you want, and its owner might trade it) and *Clip-able in 10 seconds*. **The clip:** five Epics go into a trade-up contract in the middle of the jam, and a Legendary rolls out over the car while the whole server gets the announcement.

It is built in five stages, each its own pull request. This file is the design for all of them; the Status column says what exists.

| Stage | What | Status |
|---|---|---|
| 1 | Copies: several of one car, each with a condition and maybe a Signature edition. Scrap. | Built (`Config.Collection.Copies`) |
| 2 | Trade-up contract: 5 copies of one rarity for 1 car of the next | Built (`Config.Collection.TradeUp`) |
| 3 | Player trading: car for car, between two players in a server | Built (`Config.Collection.Trading`) |
| 4 | Cash market | Built 2026-12-07 on Landon's decision (no written Roblox answer on file), `Market.Enabled` switch |
| 5 | Limited crates that retire | Built (shared `CrateSeasons`, the Green Light Crate; paused since 2026-12-10, see below) |

## Rules that hold for every stage

- **Nothing leaves the game.** No cash-out, no off-platform value, no gifting for Robux. Cash only ever buys things inside the game.
- **Cash can be bought with Robux**, so anything random that costs cash, or that uses cars a player paid for, is a paid random item under Roblox's policy: exact odds on screen before the player confirms, and refused for accounts where `PolicyService` reports `ArePaidRandomItemsRestricted`. Every copy remembers whether it was paid for (`p`): crates from a tier that is sold, dealership cars, and later anything received in a trade or bought on the market.
- **Trading and the market** are refused for accounts where `PolicyService` reports `IsPaidItemTradingAllowed == false`. Check the current policy docs before building stages 3 and 4.
- **Server authoritative and dupe-proof.** A copy has a random uid and lives in exactly one player's save. Copies change only inside a `GarageLedger` transform run by `UpdateAsync`, never by merging what a server remembers, and every operation can be asked twice without happening twice.
- **Cash sinks beat cash sources.** Scrap pays a twentieth of a car's dealership price. The market takes a fee. Trade-ups destroy four cars for every one they make.

## Stage 1: copies (built)

`Config.Collection.Copies`, shared `CarCopies`, save field `items` (`GarageLedger`), `GarageService`.

- **Several copies.** A car you already own no longer turns into cash: you keep it as another copy. At most `MaxCopies` (250) copies in a garage, all cars together; a crate can't be opened into a full garage.
- **Condition.** Every copy has a `wear` number from 0 to 1, kept to four decimals, shown as a band:

| Condition | Wear | Chance from a crate |
|---|---|---|
| Factory Fresh | 0% to 7% | 10% |
| Garage Kept | 7% to 15% | 20% |
| Daily Driver | 15% to 38% | 35% |
| High Mileage | 38% to 45% | 20% |
| Beater | 45% to 100% | 15% |

  The band is rolled by these odds, then a spot inside the band evenly. Condition changes value, never how the car drives or looks (a visual wear pass can come later).
- **Signature edition (⭐).** 10% of crate copies, whatever the car and condition.
- **The odds sheet** lists the condition odds and the Signature chance next to the car odds, because they are part of what a paid crate gives.
- **Dealership cars** are the exact car for a fixed price, so nothing about them is random: always wear 25% (a Daily Driver), never a Signature. The best copies only come out of crates. The dealership still sells a car only while you hold no copy of it.
- **Cars owned before copies** became one Garage Kept copy each (wear 10%).
- **The copy you drive** is your best one: a Signature first, then the least wear. The plate over the car shows its condition.
- **Scrap.** Any copy can be scrapped for cash: `Crates.DuplicateCash` for its rarity ($50 to $750), twice that for a Signature. The last copy of the car you are driving can't be scrapped. Scrapping your last copy takes the car out of your collection and your set (a set reward already paid stays paid, and isn't paid again). The cash is first written into the save as owed and only then paid into the wallet, so leaving at the wrong moment doesn't lose it: it arrives on the next visit.
- **Rollback:** `Copies.Enabled = false`: a repeat pays its duplicate cash again and the book hides COPIES. Copies already in saves stay there.

## Stage 2: trade-up contract (built)

`Config.Collection.TradeUp`, shared `CarTradeUp` (the rules and the exact odds), `GarageLedger.tradeUp`, `GarageService` request `"tradeup"`, the TRADE UP tab of the book.

- Hand in **5 copies of one rarity**, get **1 random car of the next rarity** (Common → Uncommon → Rare → Epic → Legendary). Legendary cars can't be traded up, and game-pass cars are never a result. CSGO uses 10; with 54 cars and about one free crate a day, 10 would take weeks. `TradeUp.Inputs`.
- **Which car:** each input gives a fifth of the chance to the cars of the next rarity in its own set, evenly between them. Three Retro Rides Commons and two Neon Nights Commons: 60% a Retro Rides Uncommon, 40% a Neon Nights one. A set with no car of the next rarity gives its share to every car of that rarity (today: Rush Hour Regulars Uncommons, Weekend Warriors Rares, and Working Stiffs, Road Ragers and Night Shift Epics).
- **Condition:** the average wear of the five inputs. No roll.
- **Signature:** only if all five inputs are Signature.
- **Odds before signing.** The contract lists every possible car with its exact percent (whole units of 0.0001% that add up to exactly 100, like crate odds), plus the condition and edition of the result. SIGN CONTRACT takes two taps and only works with that list on screen. The server works the contract out again from the save and rolls on the same list.
- **Restricted accounts** (`ArePaidRandomItemsRestricted`) can't sign a contract that holds a paid-for copy (a crate tier that is sold, the dealership, the result of such a contract, or a car owned before copies existed, whose origin the save can't tell). Contracts made only of free-crate copies stay open to them.
- The five inputs leave and the result arrives in one write (`GarageLedger.tradeUp`); if anything doesn't hold, nothing changes. The car you are driving keeps at least one copy.
- An Epic or Legendary result is announced to the server, and the result shows over your car like a crate pull.
- The delivery runs its rarity climb straight through for a contract (`known`): the rarity was named before signing, so it must not hint at a higher one.
- Policy basis (Community Standards, read 2026-12-06): "Combination Type Items that can be consumed or exchanged in combination with other items to access random outcomes" are paid random items, so the odds go on screen "before they spend".

## Stage 3: trading (built)

`Config.Collection.Trading`, shared `CarTrading`, server `GarageTrades` (run by `GarageService`), save transforms in `GarageLedger` ("Trading"), client `GarageTradeView` (the TRADE tab).

**Policy, read again on 2026-12-07** (create.roblox.com/docs/production/monetization/paid-random-items): "When `IsPaidItemTradingAllowed` is true, the user can trade virtual items that they purchased with game currency or Robux", and for everyone else creators "must not allow them to access the ability to trade the resulting outcome of a paid random item or other paid items". Every car can be paid for (crates and the dealership cost cash, and cash is sold for Robux), so the whole feature sits behind that flag, for BOTH players, and anything but a clear yes is a no. Another player is never told why someone can't trade (that would give away their age or region): the list only says "Can't trade right now".

**The flow.** TRADE tab, pick a player, INVITE. They ACCEPT (or DECLINE, which also keeps that player's invites away for five minutes). Both tap copies into their offer, up to 6 each. Both LOCK IN; any change to either offer unlocks both. After both are locked, CONFIRM stays shut for 5 seconds, then both CONFIRM and the cars swap. LOCK IN and CONFIRM carry the number of the offer the player was looking at, and the server refuses them if the offer changed since, so nobody confirms a deal they didn't see. The table always shows what you give and what you get, and warns in red when you get nothing back, give far more than you get, or give the last copy of a car. Cars for cars only: no cash, nothing random, no typed text.

**The screen** (`GarageTradeView`, redone 2026-12-07 after Landon asked for a friendlier, flashier one). The lobby lists the players in the server with their faces and one big button each; an invite that came in glows amber with ACCEPT / DECLINE. An open trade is a table: a step bar (ADD CARS, LOCK IN, CONFIRM), the two offers side by side as cards with the real car, its rarity colour and its condition, your own cars underneath (tap one to put it on the table, tap its card to take it back), one sentence that says what to do next, and the buttons. A car pops onto the table, a side that locks in turns amber with a LOCKED IN stamp, the confirm countdown is a big number between the offers, and CONFIRM breathes when it is the one thing left to press. A finished trade gets a TRADE COMPLETE screen with the cars that arrived and confetti. All of it only draws the state the server sends; the effects decide nothing. Pillar: every rival is a frenemy. The clip: two cars side by side in the jam, the Legendary pops onto the table, both sides turn amber, 3, 2, 1, TRADE COMPLETE.

**Guards** (all in `Config.Collection.Trading`):

| Guard | Value | Why |
|---|---|---|
| Roblox account age | 3 days | throwaway accounts |
| Active playtime in this game | 60 minutes | an alt would be a free-crate farm for a main account |
| Trades a day | 10 | |
| Pause between trades | 10 s | |
| A received copy can't be traded on | 3 days | slows a scammed car and cars passed down a chain. A trade-up keeps the hold of its inputs |
| The equipped car keeps one copy | always | same rule as scrap and trade-ups |
| A copy in an open offer | can't be scrapped or put in a contract | |
| Set cash reward | only for sets finished with cars you didn't get in a trade | one full set lent around a group would pay every one of them. The set still counts for the driving bonus |
| A received copy counts as paid for | always | the other player may have bought it, and the save can't tell. It keeps the trade-up rule for restricted accounts honest |
| History | last 50 trades in each save, 90 days | HISTORY on the TRADE tab. A row keeps the other player's user id, never a name: the name is looked up when the list is shown |
| Scams | a line under the list | "Selling cars for Robux or real money breaks Roblox's rules. Report scams from the Roblox menu." |

**The swap is two saves**, and no write covers both, so it is a handoff in steps under one trade id. One player is the lead (the inviter), the other follows:

1. `tradeHold` on the lead's save, then the follower's: each save checks its own copies against what the screen showed and sets them aside (`trades[id]`, held), with a note of what it is to receive.
2. `tradeCommit` on the lead's save. This one write is the decision: its held copies are gone, the received ones arrive, and a "done" note stays.
3. `tradeCommit` on the follower's save, then `tradeAck` clears the lead's note.

If a server dies or a write can't be confirmed, nothing is guessed. The lead's save is the one truth: still held and old (`StaleSeconds`, 3 minutes) means anyone may undo it there, atomically; "done" means the follower commits too, whenever it is next loaded; gone means the follower takes its own copies back. A follower never undoes by itself, and the "done" note is only removed once the follower has let go of its side, so the two saves can't disagree about who has a copy. A copy is always in `items` or in exactly one held entry. Received copies get new uids (migrated saves all use `L-<car>`). `tests/garage-ledger.luau` walks through a crash after every step.

A swap that has started runs to the end even if a player leaves: it only needs the saves.

**Not built:** trading with players in other servers, trade offers left for later, and cash in a trade (that is the market's job).

**To check in Studio** (two players: Test tab, Local Server, 2 players; `StudioSkipGuards` lets brand-new test accounts trade):
- TRADE is the fifth tab and the five tabs fit; the other player is listed; INVITE shows a toast on their screen and ACCEPT / DECLINE in their list.
- Tapping cars fills YOU GIVE on one screen and YOU GET on the other; changing an offer after LOCK IN unlocks both.
- CONFIRM counts down from 5, the swap lands, both get a toast, the copies lists change, and the plate changes if the best copy of the driven car left.
- A traded copy shows ON HOLD in the next trade; the only copy of the car you're driving can't be offered; a copy in the offer can't be scrapped.
- HISTORY lists the trade; one player leaving mid-offer cancels it with a toast for the other.
- With `StudioSkipGuards = false` the tab says "Play 60 more minutes to unlock trading" (or the account age line).

## Stage 4: the Cash market (built)

`Config.Collection.Market`, shared `CarMarket`, server `Services/GarageMarket` (run by GarageService), client `GarageMarketView`, save rules in `GarageLedger` ("The Cash market").

**Whose call this is.** On 2026-12-06 the policy pages were read and the answer was "unclear": the Community Standards ("Paid Item Trading", "Peer Trading") allow trading paid items between eligible users through `IsPaidItemTradingAllowed`, but say nothing about SELLING them to other players for an in-game currency that is bought with Robux, and an older help-centre article said users "may not trade or sell the resulting assets for Robux, real currency, or anything else of value on Roblox". Landon decided on 2026-12-07 that it does not break the Terms of Use and asked for it to be built. **No written answer from Roblox is on file in this repo.** If Roblox ever says no, set `Config.Collection.Market.Enabled = false`, publish, and restart the servers (the switch is read when a server starts): the MARKET tab goes, nothing new can be listed or bought, and every listing comes back to its owner the next time their save is written. If there is a written answer, paste it here with its date.

**What a player sees.** MARKET is the sixth tab of the book.
- **BUY:** every car that has a listing, with its lowest price. Picking a car shows its cheapest listings, each an exact copy (condition, wear, Signature or not) at a fixed price, and what that car sold for in the last 7 days. BUY has to be tapped twice. Nothing about a purchase is random, so it is not a paid random item.
- **SELL:** the player's copies, a price set with - and + buttons between the car's lowest and highest allowed price (never typed, so no player-written text; prices move in round steps and the server takes no other price, so a listing can't be marked for a friend with an odd number), what the seller is paid after the fee, LIST, and MY LISTINGS with TAKE DOWN.
- The page says that selling cars or cash for Robux or real money breaks Roblox's rules, and the BUY button's second tap says the car can't be sold or traded for 3 days.
- Listings are anonymous. Nobody sees who is selling or who bought, and nothing a player wrote is shown.

**Rules** (all in `Config.Collection.Market`):
- **Fee:** 10% of the price is taken from what the seller is paid and leaves the economy.
- **Price limits by rarity:** Common $100 to $3,000, Uncommon $200 to $6,000, Rare $400 to $12,000, Epic $800 to $24,000, Legendary $1,500 to $45,000; a Signature may ask twice the ceiling. The floor keeps a sale above what SCRAP pays; the ceiling limits how much cash one sale can move to another account.
- 6 listings per player, 3 days each, then the car comes back by itself. 20 purchases a day. 5 seconds between a player's market actions (each is a save write). 300 listings in the whole game at once (`BoardMax`, see the limits below).
- **Who may use it:** the same guards as trading. PolicyService `IsPaidItemTradingAllowed` must be true (unknown = no, and the player is only told "The market isn't available for your account"), the account is 3 days old, 60 minutes of play. If an account loses the right to trade, its listings are taken down for it. TAKE DOWN always works.
- A bought copy counts as paid for, can't be sold or traded for 3 days (`Trading.RelockDays`), and never earns a set's one-time cash.
- **No cash-out.** Cash only buys cars and crates in this game. Nothing here pays Robux, and nothing leaves Roblox.
- Any car that can be traded can be sold, limited-crate cars included; game-pass cars never (`CarMarket.accepts`).

**How a listing is kept.** The listed copy leaves `items` and is held in the seller's own save (`listings[lid]`), so it can't be driven, scrapped, traded or listed twice. One `MemoryStoreSortedMap` (`RoadRage_Market_v1`) is only the index every server reads: listing id, seller, car, wear, Signature, expiry, sorted by price. Losing the index loses nothing: the save is the truth, and each seller's server puts its rows back every ten minutes. Only a listing's own seller can take its row off the index. In Studio, when MemoryStore can't be reached, the index is a table in the server's memory. Each server reads the index at most every 3 minutes (`BoardSeconds`) and answers the front page and each car's listings from that copy, so a listing made on another server can take 3 minutes to show; one made on the same server shows at once.

**How a purchase runs** (two saves, like a trade; `tests/garage-ledger.luau` walks through it):
1. The buyer's cash is taken and a note of the purchase is written in the buyer's save. If that write can't be confirmed, the purchase stops and the cash comes back through the buyer's save, once, whether or not the note landed (`marketBuyBack`, with a mark that stops a second payment); it is never put straight back in the wallet on a guess.
2. ONE `UpdateAsync` on the seller's save decides: if the listing is still there at that price, it is removed, `owed` grows by the price less the fee and a `sold` note is left. A second buyer of the same listing loses here.
3. The buyer's save takes the copy under a new uid, or gets the cash back through `owed`.
4. The seller's `sold` note is acknowledged.
If a server dies in between, the seller's save answers what happened the next time the buyer's save is loaded: sold to this purchase (take the car), sold to someone else or gone (refund), or still listed. A purchase the seller's save knows nothing about after 3 minutes is voided there with a marker, then refunded, so it can never land later. The seller is paid the next time their save is written, in any server ("💵 From your garage (sales, refunds, scrap)").

**Known limits.**
- **Size.** Roblox's MemoryStore limits grow with players (read 2026-12-07: 64 KB + 1.2 KB per user of memory; 1,000 + 120 per player request units a minute, and reading a range costs one unit per listing). So the market holds 300 listings (about 30 KB) and each server re-reads them at most every 3 minutes. Raise `BoardMax` and lower `BoardSeconds` only as the player count grows; past a few thousand listings, split the index by rarity or by car.
- Recent sale prices are a display only (`RoadRage_MarketSales_v1`), last write wins.
- Two accounts can still move cash by agreeing on a listing; the price ceilings, the fee, the holds, the round prices and the daily cap limit how much. The ceilings are well above the dealership's prices (a Common may ask $3,000) so rare conditions and retired cars have room; lower `PriceMax` if cash selling outside Roblox shows up.
- A copy fresh out of a paid crate can be listed at once (only traded and bought copies are on hold). If "open, sell, open again" has to be slowed, give crate copies a short hold before they can be listed.
- A seller's right to trade is checked when they list and while they are online. If Roblox withdraws it while they are away, their listings can still sell until they run out (3 days at most) or they next join, when they are taken down.
- Cash a save owes (`owed`: sales, refunds, scrap) is paid into the wallet before the save has recorded the payment, as scrap cash always was. If every later write of that visit fails, the next visit pays it again. A sale makes that amount bigger than scrap did; it needs a DataStore outage, which a player can't cause.
- If a purchase's first write can't be confirmed and no later write to that save works either (five tries over 20 seconds), the cash stays taken and the server logs a `[RoadRage] Market:` warning with the amount.

**Not built:** buy orders, offers below the asking price, a price chart, selling crates.

**To check in Studio** (two players: Test tab, Local Server, 2 players; `Trading.StudioSkipGuards` lets new test accounts in):
- MARKET is the sixth tab and six tabs fit. BUY says "Nothing is for sale right now" on an empty market.
- SELL: pick a copy, move the price with the buttons (it stops at the limits), "You get" shows the price less 10%, LIST moves the copy to MY LISTINGS and off the CARS tab's copies; the only copy of the car you are driving and a copy on hold can't be listed.
- The second player (same server) sees the car on BUY when they open the tab, with the right condition and price. The seller's own listing says YOUR LISTING.
- BUY, tap again (the second tap says the car can't be sold or traded for 3 days): the buyer's cash drops by the price, the car arrives ("on hold" for 3 days), the seller gets a toast and the price less the fee.
- Two buyers on one listing: one gets the car, the other gets the cash back.
- TAKE DOWN returns the copy. Seven listings: the seventh is refused.
- With `StudioSkipGuards = false` the page says how many minutes of play unlock the market.
- Output shows no `[RoadRage]` warning about the market. The MemoryStore calls (`SetAsync` with a sort key, `GetAsync`, `GetRangeAsync` paging, `RemoveAsync`) were written from the docs and have not run yet: with the place published, list a car, stop, start again and check it is still on BUY.
- Run `tests/garage-ledger.luau` (the "Cash market" block is new and has not been run: there is no Luau runtime in the cloud).

## Stage 5: limited crates that retire (built)

Shared `CrateSeasons`, tier fields in `Config.Collection.Crates.Tiers`, CarCatalog rows with `crate = "<tier>"`.

In CSGO a case holds its own collection, and when the case stops dropping its skins only get rarer. Here:

- **A limited crate has its own cars** (`exclusive = true` on the tier, `crate = "<tier>"` on each car). It gives those cars and nothing else, and no other crate gives them. Like a skin, a limited car is a special paint job on a body the book already has: the paint is what is rare.
- **It retires on a date** (`retires = "YYYY-MM-DD"`, 00:00 UTC). From then on it is never sold and never handed out: a streak day or challenge that names it gives its `retiredGives` tier instead. Crates players still hold can be opened as before, with the same odds sheet.
- **Its cars leave the dealership the same moment**, or the dealership would put a ceiling on their value. After that the only ways to get one are a trade, and a trade-up inside the set (five in, one out, so every contract leaves fewer of them). A limited car never comes out of a trade-up's "every car of that rarity" share.
- **Until it retires everything about it has a free path**, like every crate car: each car is sold at the dealership (the crate itself was also free on day 7 of the daily rewards until 2026-12-07, when Landon cut free crates down to the challenge bonuses and the tutorial).
- **Limited cars never count toward a set reward.** A late player can't finish a retired set, so nothing that changes how the game plays (the set cash, the driving bonus) depends on one. They count for the collection score and the plate, and that is all.
- **Nothing is saved about retirement.** A crate or a copy is "retired" because of its tier and the clock (`CrateSeasons.retired(tier, now)`), so every server changes over by itself at the same second, and the book counts down on the server's clock. Once a date is set and players can see it, never move it or take it away: they buy and trade on that promise.
- **Still a paid random item.** The limited crate costs cash, so its odds sheet, the PolicyService gate and the condition and Signature odds are the same as for every cash crate. The sheet says it is limited, and how long it has left. Roblox's paid random items policy and Community Standards (read 2026-12-07) say nothing about time limits or countdowns on such items; what applies is that nothing shown may mislead, so the date on screen is the date.
- **Restricted accounts** (`ArePaidRandomItemsRestricted`) can't buy the crate. They can open the ones they earned by playing, never ones that were bought: the save counts the bought crates of each tier (`bought`), bought ones are opened first, and a restricted account opens only the rest. This also covers the Rush Hour Crate, which is earned and sold too.
- **A limited crate sold for Robux** (none today) must also be taken off sale in Creator Hub on its end date: a receipt is always granted, because that player has paid. GarageService warns at startup.

**Paused (Landon 2026-12-10, "remove the greenlight case for right now"):** the tier has `paused = true` in Config. Its card is gone from CRATES, the server refuses to sell or open it, rewards that name it give Rush Hour, and the six cars are off the dealership (each car's detail says "Not in any crate right now"). Crates players already hold stay in their saves untouched and open again when the line is deleted. Cars players own are untouched and still trade, scrap, sell and trade up as before. No refund: nothing is lost, only waiting.

**Season 1: the Green Light Crate** ($750; `retiredGives = "RushHour"`, used only if a free reward names it again). Six cars in signal-green liveries:

| Car | Body | Rarity | Chance |
|---|---|---|---|
| Go Getter | Buggy | Uncommon | 25% |
| Fresh Start | Wagon | Uncommon | 25% |
| Right of Way | Pickup | Rare | 17% |
| Jump Start | Muscle | Rare | 17% |
| Launch Day | Roadster | Epic | 12% |
| Green Wave | Hyper | Legendary | 4% |

It has **no end date yet**: the game hasn't launched. Put `retires = "YYYY-MM-DD"` on the tier when the season's end is decided; the card then counts down. The next season is a new tier, a new set and its rows (Amber and Red are the obvious next two).

**The clip** (*Clip-able in 10 seconds*, *Every rival is a frenemy*): the last day of the season, a Green Light Crate climbs to Legendary and the Green Wave rolls out; a month later it is the car everyone in the jam asks to trade for.

**To check in Studio:**
- CRATES shows a fifth card, GREEN LIGHT CRATE, tagged LIMITED with its price; DETAILS lists exactly six cars adding up to 100% and says the crate is limited. The other four crates' odds are unchanged (no Green Light car in them).
- CARS shows a Green Light set whose header says "LIMITED · only from the Green Light Crate"; each car's detail says "Only in the Green Light Crate" with its chance and a dealership price.
- Buy and open one: the delivery plays, and the copy is in COPIES.
- Then set `retires = "2020-01-01"` on the tier in Config and press Play again: the card says RETIRED and has no GET, OPEN still works on a crate you hold, DETAILS says retired and has no BUY, the Green Light cars say RETIRED where the price was and can't be bought, and the set header says RETIRED. Take the date out again afterwards.
- TRADE UP: five Green Light Uncommons list only the two Green Light Rares; five regular Uncommons never list a Green Light car.

## ⚡ Powers are copies too (built 2026-12-10)

Landon (2026-12-10): the 🔫 Laser Blaster is a Legendary item with the same tradeable properties as
the cars (and the 💣 Bomb, an Epic, the 🛢️ Oil Cannon, an Epic with its own $6,000 dealership price, the 🛢️ Oil Slick, a Rare, and the 🛡️ Force Field, the only Common, work the same way). It is a `CarCatalog` row with `power = "Laser"` in its own "Powers" set, so every stage
above handles it without new code paths: crates roll it with the Legendaries (so it is on every odds
sheet that has a Legendary share), the dealership sells it at the Legendary price (and the ⚡ POWERS shop for 500,000 🔩 Bolts, the same
fixed-wear dealer copy, marked `o = "bolts"`: it starts on hold for 7 days and may ask at most its
dealership price on the Cash market, Landon 2026-12-10: sellable for cash "I just don't want it to crash
the economy"), and copies,
trading, the market and trade-ups treat it like any car. Only three things differ: `Garage.equip`
refuses it (it is never driven), it never counts toward a set reward (`Ledger.completedSets`, the
book's set counter), and it is never a daily deal. `CarBody.build` draws it as a ray gun. Owning
a copy lets you use it (`LaserService`, `GarageService.owns`).

## The owner's bound copies (built 2026-12-10)

`Config.Collection.OwnerGrant` gives the game's owner one free copy of every car (on live servers, not
only Studio). Those copies carry `b = true` in the save: GarageLedger refuses them in `scrap`,
`tradeUp`, `tradeHold` and `marketList` (why `"bound"`), and the services say so first. So dev copies
never reach another garage, the market or the wallet. Every set is marked paid at the grant, and
bound copies never count toward set cash. Anything new that takes a copy out of a garage must refuse
`item.b` too.

## What to check in Studio (stage 2)

1. The book has a fourth tab, TRADE UP. Its rarity buttons show how many copies you have of each.
2. Tap five Commons: the right side fills, shows "Gives 1 Uncommon car" with a condition, and lists the possible cars with percents that add up to 100.
3. The only copy of the car you are driving says DRIVING and can't be picked.
4. SIGN CONTRACT, then TAP AGAIN: the delivery plays for the new car, the five are gone from COPIES, and the new car's condition is the average.
5. Five Signature copies give a Signature; four don't.
6. With four cars in the contract SIGN does nothing.

## What to check in Studio (stage 1)

1. Join with an old save: every car you owned is still there, the plate says GARAGE KEPT, and COPIES (1) shows on the car.
2. Open several crates: each card shows a condition; a car you already own says COPY and its card in the book says "Owned x2".
3. DETAILS on a crate: the condition odds, the Signature chance and the scrap values are listed, and nothing says "cash" next to a car.
4. COPIES on a car with two copies: best first, SCRAP takes two taps, the cash arrives once, and the row is gone.
5. The only copy of the car you are driving has no SCRAP button.
6. Buy a dealership car: it is a Daily Driver, 25.00% wear.
7. Leave and rejoin: the same copies with the same wear.
