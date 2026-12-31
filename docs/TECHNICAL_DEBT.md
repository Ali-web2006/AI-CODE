# Technical debt

Severity: **Critical** destroys player data or breaks the game's core rules. **High** blocks a
planned milestone or misleads players. **Medium** and **Low** can wait. Paths are under `src/`.
"Milestone" refers to [DEVELOPMENT_ROADMAP.md](DEVELOPMENT_ROADMAP.md).

## Critical

### TD-1 Saves can be destroyed or lost (M1)
**Fixed in M1 and covered by tests; awaiting the Studio check.** The table records the old behaviour.

| Case | What happens | Where |
|---|---|---|
| P1 | A new campaign's first autosave replaces the player's earlier save; the first write reads the revision, then overwrites | `ServerScriptService/App/CampaignRepository.luau:144-151` |
| P2 | After a host change, the autosave writes the campaign into the new host's slot, replacing theirs | `App/CampaignHost.luau:428-441` |
| P3 | The last player leaving removes the host, so the shutdown save is skipped (up to 300 s lost) | `App/CampaignHost.luau:645-652`, `Services/CampaignService.luau:60-64` |
| P4 | Reading save information adopts the newest revision, so an older server then overwrites it | `CampaignRepository` with `CampaignHost.handleGetSaveInfo` |
| P5 | A rejected load (newer format, changed content) is followed by an autosave over it | same |
| P6 | After a conflict every autosave fails and nobody is told | `CampaignHost` |
| P7 | A command made while a save is being written is marked as saved | `CampaignHost.saveForHost` |

All seven reproduced by probe. The fix does not depend on the order in which Roblox removes the
player and runs `BindToClose`. Still open, by design: if DataStores are down at start, production
falls back to memory, which the interface states.

### TD-2 Unlimited manpower and free debt (M2)
**Fixed in M2, covered by tests and passed in Studio.** The old behaviour:

`Military.processMonth` refills a province's levies without counting the men already under arms
(`Simulation/Military.luau:972-996`), raising never checks gold (`checkRaiseArmy`), and merging
frees places under the 12-army limit. Twenty years of raising: Stark 670,910 men, treasury
-136,873, morale 100.

### TD-3 Disbanding teleports and resets (M2)
**Teleport fixed in M2.** Still open, by choice: disbanding on your own land and raising again
at once renews supply and starting morale. The old behaviour:

`applyDisbandArmy` returns survivors instantly to any of the house's levy pools. An army at King's
Landing or at sea is home at once; raising at Winterfell and disbanding moved 5,324 men into White
Harbor; a disband and re-raise turns morale 3 into 65 and supply into 100.

## High

| ID | Problem | Evidence | Milestone |
|---|---|---|---|
| TD-4 | Relations have no consequence; envoys are pure spending (45% of AI gold) | No economy, army or movement code reads a relation score | M4 |
| TD-5 | Map geometry disagrees with adjacency: 18 pairs touch but cannot march, 7 links do not touch, about 79% of Dragonstone lies on the mainland, 5 sea lanes cross land | Geometry probe over `MapData` and `ProvinceDefinitions` | M3 |
| TD-6 | The main map now follows ownership and takes colours from `HouseDefinitions`; `MapData` still carries unused house palettes, crest spots and a region owner that `generate_map.py` and the map test expect | `MapData.houses` | M3 |
| TD-7 | A dead ruler or commander saves but cannot be loaded | Forced-death probe: "ruler 'robert_baratheon' is dead" | M4, before any death exists |
| TD-8 | Client sync and `PersistenceService`'s DataStore calls have no tests (the services' wiring is tested since M1) | 29 of 40 injected bugs passed every check at the audit | M4 (sync) |
| TD-9 | Supply and disbanding use one rule since M2 (origin until halfway); contact between armies, including crossing on the road, does not exist yet | `MilitaryRules.groundOf` | M4 |
| TD-10 | Host is whoever joined first; a stranger can load their save over everyone, and the owner cannot take it back | Security probe | M1 covers the data loss; the rule is a later decision |
| TD-11 | Traced coastline from an image of unknown rights; Westeros names | [ASSETS.md](../ASSETS.md) | Decisions D2, D3 |

## Medium

| ID | Problem | Evidence |
|---|---|---|
| TD-12 | Bandwidth per client at top speed: 13 KB/s with no armies, about 104 with 120 busy armies (about 50 is a sensible ceiling, from general knowledge). The 12-month ledger is resent on every house change; views are rebuilt per player | Lune measurement |
| TD-13 | Day cost under 1 ms at 120 armies (today's cap), about 12-15 ms at 500, 80-90 ms at 1,000: each army waiting for ships re-sorts all armies (`Military.luau:270`) | Lune measurement |
| TD-14 | With more houses than the AI monthly budget, evaluation bunches (16 months on, 84 off at 100 houses) | Probe |
| TD-15 | No fog of war; every client receives all treasuries and troops | `Snapshot.luau` |
| TD-16 | All economy, levy, AI and interface code treats a province's owner as sovereign; the cost of adding lieges rises with each feature | Code reading |
| TD-17 | Thin family data (13 of 52 characters have a mother; several brothers share no parent) | Character probe |
| TD-18 | Content validator accepts impossible data | Probe |
| TD-19 | Phone layout: about 8 px text, desktop layout on landscape phones | Computed |
| TD-20 | `verify.sh` skips the API and type checks when downloads are missing and still prints "All checks passed"; a test filter matching nothing exits 0; no CI | `scripts/verify.sh`, `tests/run.luau` |

## Low

- `RateLimiter.forget("u:1")` also clears user 12345.
- Call all levies does not say which province it skipped; idle commanders are not given to leaderless armies.
- The chronicle is not saved, and is not cleared when a campaign is loaded.
- Commander choices that look wrong for the lore.
- Temporary lobby title "Iron Throne — Local Test".
- `docs/ARCHITECTURE.md` overstates two guarantees (old server cannot overwrite; final save in
  `BindToClose`) and says save retries wait 1, 2 and 4 s where the code waits 1 and 2.
