# Current systems inventory

Classes used:

| Short | Meaning |
|---|---|
| **V** | Implemented and verified headlessly (never in Studio) |
| **U** | Implemented but unverified (needs Studio or a test that does not exist) |
| **P** | Partially implemented |
| **B** | Broken |
| **M** | Missing |
| **A** | Architecturally problematic |
| **D** | Needs a design decision |

Problem IDs (`TD-n`) refer to [TECHNICAL_DEBT.md](TECHNICAL_DEBT.md). Paths are under `src/`.

## A. Strategic map

| Feature | Class | Notes |
|---|---|---|
| Pan, zoom, pinch, flights, zoom levels | V | `MapController`, `MapConfig`. How it feels needs Studio |
| Polygon fills and borders | U | WedgeParts in ViewportFrames plus Path2D |
| Selection, hover, information | V | Selection outlines every sub-territory, so inner lines show |
| Realm, Relations, Wealth, Military modes | V | Read live state. Wealth and Military never show the owner |
| Houses (default) and Terrain modes | A | Static `MapData`; unchanged after a change of owner (TD-6) |
| Ownership borders that move | M | Borders are fixed outlines |
| Province borders | M | Only sub-territory and region lines |
| Geometry against march routes | B | TD-5 |
| Land coverage of all 34 provinces | V | Every province has land and its holding sits inside it |
| Terrain (mountains, forests, snow, desert, marsh) | P | One flat colour per province, no relief or symbols |
| Rivers, roads, sea lanes on the map | M | Exist only as adjacency kinds |
| Settlements | P | 35 markers; the closer zoom levels add none |
| Labels | P | Houses, three special features, holdings; no kingdom, province or sea names |
| Subordinate territories | P, D | 62 unnamed sub-territories; no minor-house holdings drawn (Frey and Bolton land is painted as their overlords') |
| Army tokens and routes | V | Movement is a straight line, which crosses sea or a third province on some links |
| Phone performance | U | About 14,500 land parts (half for the atlas), 3,000 crest parts, 408 paths; unmeasured on a device |

## B. Economy

| Feature | Class | Notes |
|---|---|---|
| Monthly income, expenses, ledger | V | `Economy`, `EconomyRules` |
| Province development | V | A finite money sink: maxing everything costs about 21,700 gold |
| Army upkeep, pro rata by day | V | |
| Construction and buildings | M | Only an empty modifier hook (`MilitaryRules.poolModifiers`) |
| Debt consequences | M | A crisis event and blocked purchases only (TD-2) |
| Population, trade, resources, food, crises | M | |
| Economic AI | P | Develops by payback time |
| Balance | P | Tyrell holds about 11,500 gold after 20 years with nothing to spend it on |

## C. Military

| Feature | Class | Notes |
|---|---|---|
| Raise, move, stop, split, merge | V | 4,200 fuzzed commands: no invariant violations, save or replication mismatches. Split only halves |
| Call all levies | P | Silently skips provinces it cannot ship (The Arbor needs 72 ships, Tyrell has 67) |
| Disband | B, A | TD-3 |
| Recruitment and manpower | B | TD-2 |
| Sea transport | V | Ships are a number, not fleets |
| Starvation, desertion, upkeep | V | |
| Supply | P | Own or foreign ground only; no supply lines |
| Unit categories | P | Four classes, twelve units; counters, terrain and siege values are never used in play |
| Quality, equipment, experience, organisation, reinforcement | M | An army is `{unitId = men}` |
| Morale | P | Stored and changed; affects nothing |
| Commanders | P | Chosen automatically; no assign command; leaderless armies stay so |
| Strength rating | V | Display only |
| Army position during a march | A | TD-9 |
| War, casus belli, objectives, peace, surrender, exhaustion | M | |
| Contact, battles, casualties, retreat, prisoners | M | Hostile armies can stand in one castle |
| Sieges | M | Only garrison counts |
| Occupation | P | `occupierHouseId` affects income and levies; no game code sets it |

## D. Diplomacy

| Feature | Class | Notes |
|---|---|---|
| Relation score with history, baselines and drift | V | `Diplomacy`, `DiplomacyRules` |
| Envoys | P | Changes a score nothing reads except the AI's choice of whom to court. No accept or refuse (TD-4) |
| Alliances, rivalries, treaties, marriage, threats, hostages, betrayal | M | |
| War declarations and peace | M | |
| One-sided grudges | D | One shared score per pair rules them out |

## E. House AI

| Feature | Class | Notes |
|---|---|---|
| Scheduled, seeded, scored decisions through the player's commands | V | Highest score wins; a coin flip only on whether to act |
| Personality | P | Four numbers from ruler traits |
| Ambitions, threat, opportunity, territory, risk, memory | M | |
| Military decisions | M | Ignores armies marching onto its land |
| Scoring across action types | A | Development, envoys and a wealth floor use different scales |
| AI spending an absent player's gold | D | `SessionRegistry` reserves the house; the AI governs it |

## Characters, dynasties, feudal order, events

| Feature | Class | Notes |
|---|---|---|
| Character records (52; dates, family, faith, six skills, traits) | P | Family, faith and epithet are display only |
| Skills with effects | P | Stewardship, diplomacy, martial. Intrigue, learning and prowess do nothing |
| Aging events, death, birth, marriage, succession, inheritance, claims, legitimacy | M | Unchanged after 20 years; a forced ruler death breaks loading (TD-7) |
| Opinions, friendships, rivalries | M | |
| Lieges, vassals, titles, obligations, loyalty, factions, rebellion | M | Ten sovereign houses |
| Chronicle | P | A notification log: not saved, capped at 60, empty after rejoining, not cleared on load |
| Events with choices | M | |

## Content, interface, assets

| Feature | Class | Notes |
|---|---|---|
| Data-driven content | V | Adding a character is one line; a province also needs map geometry |
| Content validator | P | Accepts impossible family dates, sibling marriage, martial 9999, a four-year-old ruler |
| Screens: lobby, top bar, province, realm, military, diplomacy, chronicle, campaign menu | V | Mock engine only; no dead buttons found |
| Character, family, court, war and settings screens | M | |
| Look | P | Themed, mostly rows of numbers, no portraits; panel shields are single letters |
| Phone layout | A | The scale floor of 0.6 gives about 8 px text; landscape phones get the desktop layout (computed, not seen) |
| Lore details | P | Commander picks look wrong for several houses (Jaime before Tywin; Night's Watch Benjen; Theon in the Greyjoy pool) |
| Temporary lobby title "Iron Throne — Local Test" | B | `LobbyScreen` line 71, left from your earlier test |
| Assets | D | No uploaded images or models; see [ASSETS.md](../ASSETS.md) and decisions D2, D3 |

## F. Architecture, networking, persistence, multiplayer

| Feature | Class | Notes |
|---|---|---|
| Client, server and shared separation | V | No violations found |
| Server authority and payload validation | V | 200,000 hostile requests: no crash, no invariant violation |
| Serializer, migration, checks before swapping state | V | |
| Save slots, autosave, shutdown save | B | TD-1 |
| Roblox adapters (remotes, heartbeat, DataStore, shutdown) | U | Never executed by any test (TD-8) |
| Snapshot and sequenced deltas | V | |
| Rate limiting | P | Forgetting user 1 also clears user 12345 |
| Join, leave, reconnect, host change | P, D | First joiner is host; a returning owner does not get it back (TD-10) |
| Pause rights | D | A non-host can stall a game by pausing repeatedly |
| Hidden information | M | Rival treasuries and troops are sent to every client |
| Scale | A | TD-11 |

## G. Testing

See [TEST_COVERAGE.md](TEST_COVERAGE.md). There is no continuous integration.
