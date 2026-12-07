# The car economy

Landon, 2026-12-06: "an economy similar to CSGO but for the cars", plus a trade-up contract. Cars stop being a checklist and become things with a value: two copies of the same car can be worth different amounts, and they can be traded up, traded and sold.

**Pillars:** *Every rival is a frenemy* (the Factory Fresh Signature beside you is the one you want, and its owner might trade it) and *Clip-able in 10 seconds*. **The clip:** five beaters go into a trade-up contract, the delivery climbs past Epic, and a Signature Legendary rolls out.

It is built in five stages, each its own pull request. This file is the design for all of them; the Status column says what exists.

| Stage | What | Status |
|---|---|---|
| 1 | Copies: several of one car, each with a condition and maybe a Signature edition. Scrap. | Built (`Config.Collection.Copies`) |
| 2 | Trade-up contract | Designed below |
| 3 | Player trading | Designed below |
| 4 | Cash market | Designed below |
| 5 | Retired crates | Designed below |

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

## Stage 2: trade-up contract

- Hand in **5 copies of one rarity**, get **1 random car of the next rarity** (Common → Uncommon → Rare → Epic → Legendary). Legendary cars can't be traded up. CSGO uses 10; with 54 cars and about one free crate a day, 10 would take weeks. `Config.Collection.TradeUp.Inputs`.
- **Which car:** weighted by the sets of the inputs. Each input adds one ticket to its own set; the result's set is drawn by tickets, then a car of the next rarity in that set evenly. A set with no car of the next rarity gives its tickets to the whole next-rarity pool. (Three Retro Rides cars in: 60% a Retro Rides car out.)
- **Condition:** the average wear of the five inputs. No roll.
- **Signature:** only if all five inputs are Signature.
- **Before confirming** the contract shows every possible car with its exact percent, the resulting condition and edition. Refused for restricted accounts when any input was paid for.
- The inputs are destroyed and the result is minted in one write.

## Stage 3: trading

- Car-for-car between two players in the same server: each side offers up to 6 copies, both lock in, a 5-second countdown, both confirm. Changing an offer unlocks both sides.
- The swap is two saves. It runs as a two-phase handoff keyed by a trade id, so a server crash can't duplicate or lose a copy: copies are locked in both saves first, then moved, and an unfinished trade is finished or undone at the next load.
- **Guards:** a copy received in a trade can't be traded again for 3 days; 10 trades a day; no cash in trades (cash moves through the market, where the fee applies); accounts under 3 days of playtime can't trade; a log of the last 50 trades in each save.
- Trading away your last copy takes the car out of your collection, and you can't drive it any more.

## Stage 4: the Cash market

- List a copy for cash (min and max price per rarity). Listings live in a `MemoryStoreSortedMap` per car with the copy held in escrow in the seller's save.
- The book shows the lowest listing and a 7-day price history per car and condition.
- **Fee:** 10% of the sale leaves the economy.
- Buying is a fixed price for an exact copy (car, condition, edition shown), so nothing about it is random.

## Stage 5: retired crates

- Crate tiers get seasons. A retired tier is no longer earned or sold; unopened ones can still be opened, and its cars stay tradeable and at the market, so they get rarer over time.
- A retired crate's cars leave the dealership too, or the dealership would cap their price.

## What to check in Studio (stage 1)

1. Join with an old save: every car you owned is still there, the plate says GARAGE KEPT, and COPIES (1) shows on the car.
2. Open several crates: each card shows a condition; a car you already own says COPY and its card in the book says "Owned x2".
3. DETAILS on a crate: the condition odds, the Signature chance and the scrap values are listed, and nothing says "cash" next to a car.
4. COPIES on a car with two copies: best first, SCRAP takes two taps, the cash arrives once, and the row is gone.
5. The only copy of the car you are driving has no SCRAP button.
6. Buy a dealership car: it is a Daily Driver, 25.00% wear.
7. Leave and rejoin: the same copies with the same wear.
