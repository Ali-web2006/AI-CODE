# Architecture

Iron Throne is a server-authoritative grand-strategy simulation for Roblox, written in typed
Luau and synchronised into Studio with Rojo. This document describes how the code is organised,
how data flows, and where future systems plug in.

## 1. Layers

```
src/
├── ReplicatedStorage/Shared/        Shared by server and client. No privileged mutation.
│   ├── Config/GameConfig.luau        Every tunable constant (deep-frozen)
│   ├── Types/GameTypes.luau          Typed schema: definitions, campaign state, commands, events
│   ├── Data/                         Immutable content
│   │   ├── World/                    Provinces, terrain, holdings, regions, MapData, SigilArt
│   │   ├── Houses/                   House identities and heraldry
│   │   ├── Characters/               Traits, cultures, faiths
│   │   ├── Military/                 The unit table: classes, counters, units, house compositions
│   │   ├── Bookmarks/                Scenarios: start date, rulers, ownership, relations, characters
│   │   └── Content.luau              Single entry point: indexed, frozen content
│   ├── Rules/                        Pure formulas (economy, diplomacy, traits, character facts,
│   │                                 military pools and armies, the map grid, movement, war, battles)
│   ├── Net/Protocol.luau             Remote names, command names, result codes
│   ├── Text/EventText.luau           Player-facing narrative text for events
│   └── Util/                         CalendarDate, DeterministicRng, Signal, TableUtil
├── ServerScriptService/
│   ├── Bootstrap.server.luau         The only server Script
│   ├── Simulation/                   Pure Luau domain layer. No Roblox services.
│   ├── App/                          Application layer: sessions, request routing, persistence. No Roblox services.
│   └── Services/                     Thin Roblox adapters: Heartbeat, remotes, DataStore
└── StarterPlayer/StarterPlayerScripts/
    ├── ClientBootstrap.client.luau   The only client LocalScript
    ├── Controllers/                  Net transport, replica, state sync, actions, map, UI orchestration
    └── UI/                           Theme, components, tooltip, screens and panels
```

Dependency rules (enforced by structure, checked in review):

* `Shared` never requires server or client code.
* `Simulation` and `App` never call Roblox services (only `game:GetService("ReplicatedStorage")` to
  reach shared modules). They are therefore executable headlessly. The test suite runs them
  under Lune with the real `require(script.Parent.X)` paths.
* `Services` are the only server modules that touch `Players`, `RunService`, `DataStoreService`,
  `HttpService` or remotes.
* The client never mutates game state. It reads the replica and sends commands.
* No circular requires: domain modules receive a `SimContext` (state, config, journal,
  diagnostics, session predicate) instead of requiring `Simulation`.

The suggested service list in the brief (`HouseService`, `ProvinceService`, …) was deliberately
not created as empty modules. Their responsibilities live in focused domain modules (`Economy`,
`Diplomacy`, `Military`, `War`, `CampaignState`, `AIDirector`, `WarAI`), and Roblox-specific
concerns live in three adapters. Each day the armies move (`Military`), then meet (`War`: battles
and sieges), then computer houses at war give their orders (`WarAI`).

## 2. The authoritative flow

```
Player input (button)
  -> ActionController.run            (client: busy guard, own thread)
  -> NetClient.request               (RemoteFunction "Command")
  -> RemoteService                   (server adapter, passes through untouched)
  -> CampaignHost.handleRequest      type checks, session lookup, token-bucket rate limit,
                                     payload schema, routing
  -> CommandProcessor.submit         command lookup, schema, actor can act,
                                     command.validate (ownership, cost, cooldown, limits),
                                     command.execute in pcall, post-condition invariants
  -> Economy / Diplomacy / Military  domain operation mutates CampaignState exactly once
  -> ChangeJournal                   marks dirty entities and records structured events
  -> CampaignHost.collectReplication per-player, sequenced deltas (RemoteEvent "StateDelta")
  -> StateController / ReplicaStore  merge; gap or resync -> fetch full snapshot
  -> UI panels                       refresh only what changed
```

AI rulers use the same `CommandProcessor.submit` with an `ai` actor, so they cannot skip costs or
validation.

## 3. State model

| Kind | Where | Notes |
|---|---|---|
| Immutable content | `Shared/Data` via `Content` | Identity, geography, heraldry, traits, bookmarks. Deep-frozen. |
| Mutable campaign state | `CampaignState` (server) | Plain tables keyed by stable string ids; no Instances; serializable. |
| Player session state | `SessionRegistry` (server) | Player-to-house control, host, reconnect reservations. Not saved with the campaign. |
| Runtime-only helpers | `Simulation` | Clock accumulator, change journal. Never saved. |
| Presentation state | `UIController` (client) | Selected province and army, pending move order, active tab, panel visibility. |
| Persisted data | DataStore slot per host | Versioned save record (§7). |

Entity separation: realm, house, character, province and (in later phases) title are distinct
entities. In Phase 1 a house is the political actor. Characters belong to houses and are fully
owned by campaign state, because they will be born, marry and die. Provinces keep geography in
content and only mutable fields in state.

### Authoritative fields

| Field | Changed only by |
|---|---|
| `clock.date`, `clock.lastProcessedMonthIndex` | `Simulation.advanceDay` / `processMonth` |
| `clock.speed`, `clock.paused` | `Simulation.setSpeed/setPaused` via host policy |
| `houses[id].treasury` | `Economy.processMonth` (army upkeep included), `Economy.develop`, `Diplomacy.applyImproveRelations` |
| `houses[id].ledger` | `Economy.processMonth` |
| `houses[id].armyUpkeepAccrued` | `Military.processDay` (each army adds its monthly upkeep every day), `Economy.processMonth` (charges it divided by the days of the month, then resets it) |
| `provinces[id].ownerHouseId` | bookmark (Phase 2 adds conquest) |
| `provinces[id].occupierHouseId` | reserved for Phase 2 (occupied provinces yield nothing to the owner) |
| `provinces[id].development` | `Economy.develop` |
| `provinces[id].levies`, `provinces[id].garrisonTroops` | `Military`: raising empties a levy pool, disbanding refills it, `Military.processMonth` replenishes both, up to what the realm can muster |
| `armies[id]`, `nextArmySerial` | `Military` commands, `Military.processDay` (movement, merging on arrival, supply, attrition, desertion) and `Military.processMonth` (unpaid desertion, which can break an army up, and commanders for leaderless armies) |
| `relations[key].score` | `Diplomacy.applyImproveRelations`, monthly drift |
| `rng.state` | every random decision (`DeterministicRng`) |

`StateInvariants.check` verifies all of the above. It runs on every loaded save and in the tests.

### Armies

An `ArmyState` (`GameTypes`) is keyed `army_<serial>`; the serial comes from `nextArmySerial` in
state, so ids are deterministic and never reused within a campaign. Every campaign starts at
`army_1` and a loaded save restores its own serial, so after a load an id can name a different
army (even another house's) than it did before: clients must not carry an army id across a full
snapshot. It holds its house, origin (which names it), commander, units (`unitId -> men`), morale,
supply, flags and its movement:

* `x`, `y`: where it stands, in map units. `locationId` is the province under it and `cameFrom`
  the one it came from (the way back out of a hostile gate).
* `trip` (nil when idle): `{ points, days, kinds, depart, fare, ships }`. `points` is a flat list
  of map points, `days[i]` the days after `depart` at which point `i` is reached, `kinds[i]` what
  the segment from `i` is (`march`, `load`, `sail`, `unload`). `MovementRules.at` gives the
  position on any day, so the client can draw it without further messages.
* `fleeing` (running from a lost battle) and `landedDay` (weakened for a while after landing).

`Rules/MapGrid` builds the grid from `MapData` on first use (a fraction of a second) and holds the
one shortest-path search. `Rules/MovementRules` plans marches and voyages from it; both are shared,
so previews and the server agree. `Simulation/Movement` advances armies daily in this order:
contacts (`War.meet`), borders crossed, hostile gates, arrivals. A battle is keyed by the province
it began in and holds its point and the ids of its armies.

An army is marked dirty when it enters a province, halts, changes activity, merges, or when
supply, morale or men change (every `SupplyTickDays`). Its house is marked too when the house view
can change (troops, upkeep, ships in use). Ships are derived, not stored: a house's fleet is the
sum of `MilitaryRules.ships` over the provinces it holds, and ships in use are those named by its
armies' trips. Commanders are characters of the house, at most one army each.

### Relations are symmetric

One `RelationState` exists per unordered pair, keyed `"<smaller id>|<larger id>"`. It represents
the standing between two houses as political entities, and treaties will attach to the same
record. Directional, personal feelings belong to the future character-opinion system and are
deliberately not stored here.

## 4. Time and scheduling

* `GameClock` converts real server seconds into whole days. Speeds are 0.40, 0.15 and 0.05 s/day.
  Pause is a separate flag, so resuming restores the previous speed.
* One `RunService.Heartbeat` connection drives the whole campaign. There are no per-entity loops.
* A server hitch can produce at most `MaxDaysPerStep` (10) days. Any backlog beyond that is
  discarded, so there is no catch-up spiral.
* `Simulation.advanceDay` advances the `CalendarDate` (365-day calendar, no leap years), runs the
  daily systems (`Military.processDay`: arrivals, departures, gathering, a day of army upkeep
  accrued, and every 5 days supply, morale and attrition) and, when the month changes, runs the
  monthly systems for the month that ended: Economy (the accrued army upkeep included), Military
  (levy and garrison refill, unpaid desertion, commanders), Diplomacy drift, AI. On the first day of a month the daily systems
  run before the monthly ones, so a settlement covers the days from the 2nd of its month to the
  1st of the next: as many days as the month has.
* The monthly guard: `lastProcessedMonthIndex` increases exactly once per month. Processing a month
  at or before it is refused and logged. Scenario D verifies this under constant speed changes,
  pauses and hitches.

Multiplayer clock policy (`GameConfig.Sessions`):
* The host is the longest-connected player. The role passes on when the host leaves.
* The host sets the speed and resumes the campaign.
* Any player who leads a house may pause.
* When nobody leads a house, the clock pauses automatically.

## 5. Network contract

Remotes are created by `RemoteService` in `ReplicatedStorage.IronThroneNet`:

| Remote | Type | Direction | Payload |
|---|---|---|---|
| `Command` | RemoteFunction | client → server | `(commandName, payload?)` → `{ ok, code, message, data? }` |
| `Sync` | RemoteFunction | client → server | `()` → `{ seq, campaign, session }` or nil if rate limited |
| `StateDelta` | RemoteEvent | server → client | `{ seq, campaign?, events?, session?, resync? }` |
| `Avatar` | RemoteEvent | client → server | `(characterId)`: build that avatar; ignored unless listed and not yet built |

The server never calls `InvokeClient`. Commands (see `Protocol.Commands`) and their payload schemas:

| Command | Payload | Authorisation |
|---|---|---|
| `SelectHouse` | `{ houseId }` | connected, no house yet, house free and not reserved |
| `SetPaused` | `{ paused }` | pause: host or any house leader; resume: host |
| `SetSpeed` | `{ speed }` (1..3) | host |
| `DevelopProvince` | `{ provinceId }` | leads the owning house (house taken from the session) |
| `ImproveRelations` | `{ targetHouseId }` | leads a house |
| `RaiseArmy` | `{ provinceId }` | leads the house that holds the province; enough levies; army limit |
| `RaiseAllLevies` | `{ provinceId }` (the rally province) | leads the house that holds it; army limit |
| `MoveArmy` | `{ armyId, provinceId }` (march to its castle) | leads the army's house; the army is free; a way overland exists |
| `MarchTo` | `{ armyId, x, y }` | as `MoveArmy`, to a point on land |
| `SailArmy` | `{ armyId, x, y }` | as `MoveArmy`; enough free ships and gold for the fare (not needed from an island); a voyage exists |
| `StopArmy` | `{ armyId }` | leads the army's house; the army has orders |
| `SplitArmy` | `{ armyId }` | leads the army's house; idle; each half at least 100 men; army limit |
| `MergeArmies` | `{ armyId, intoArmyId }` | leads both armies' house; both idle and close together |
| `DisbandArmy` | `{ armyId }` | leads the army's house |
| `DeclareWar` | `{ provinceId }` (the war goal) | leads a realm head; not at war or under truce with the owner's realm, not on good terms, not the owner's last holding |
| `OfferPeace` | `{ targetHouseId, terms }` (`white`, `demand`, `yield`) | leads a realm head at war with the target realm; `demand` needs war score 50 |
| `GetSaveInfo` | none | connected; 3 s cooldown |
| `SaveCampaign`, `LoadCampaign` | none | host; 10 s cooldown |
| `LeaveHouse` | none | leads a house; returns that player to the lobby and the AI governs the house |
| `NewGame` | `{ confirm }` | host; no save in progress; `confirm` when other players are connected or there is unsaved progress (else `ConfirmRequired`). Restarts at the bookmark, releases every house, claims no save slot |
| `OverwriteSave` | none | host; only after a `SaveCampaign` of theirs answered `OverwriteRequired` |
| `DebugAdvanceMonth` | none | host, development environment only |

Army commands return the result codes `NotEnoughTroops`, `NoPath`, `NotEnoughShips` and
`LimitReached` besides the common ones.

Deltas carry only the entities marked dirty since the last flush, built per viewer by `Snapshot`.
In Phase 1 all campaign state is public; events are filtered by audience. Each player has their
own sequence number. Armies are the one collection whose entities disappear (merged, disbanded,
deserted): a delta lists them in `campaign.removedArmies` (sorted ids) and `ReplicaStore` deletes
them. Views added for the military:

* `campaign.armies[id]`: `{ id, houseId, originId, commanderId?, locationId, x, y, cameFrom?,
  trip?, fleeing, landedDay?, units, troops, morale, supply, gather, starving, strength, upkeep,
  speed }`
* province views add `levies, leviesMax, garrisonTroops, garrisonMax, ships` (`garrison` remains
  the gold upkeep of the garrison)
* house views add `budget.armyUpkeep` and `military = { raised, levies, leviesMax, garrisons,
  garrisonsMax, total, ships, shipsInUse, armies }`
* the clock view adds `dayNumber`, the time base of `trip.depart`

A gap, or a `resync` marker (sent after a load), makes the client fetch a full snapshot. Flushes
are batched every `ReplicationInterval` (0.1 s) and forced right after each player request.

## 6. Security

Implemented in `CampaignHost.handleRequest`, `PayloadSchema`, `RateLimiter` and `CommandProcessor`:

* Command name type and length are checked.
* Per-player token bucket: 8 burst, 3/s refill. Storage commands have extra cooldowns.
* Strict payload schemas reject:
  * non-table payloads
  * metatables
  * unknown or non-string keys
  * more than 8 keys
  * ids over 48 characters or outside `[A-Za-z0-9_]`
  * map coordinates that are not finite numbers from 0 to 2,000
  * NaN or fractional speeds
* The acting house always comes from the server-side session, never from the payload.
* Ownership, cost, limits and cooldowns are validated at execution time, against current state.
* `execute` runs in `pcall`. Commands compute first and mutate last. Treasuries are checked after
  every command.
* Rejections are logged through `Diagnostics.throttled`, so spam cannot flood the output.

Scenario H covers this, including 2,000 fuzzed requests that must never throw or create gold, and
1,500 fuzzed army orders over five months of play that must keep every invariant and every gold
change in the ledger.

## 7. Persistence

Phase 1 persists one campaign slot per host player (`host_<userId>`):
* In development (Studio), saves go to the DataStore `IronThrone_DEV_Campaigns_v1`.
* In production, they go to `IronThrone_Campaigns_v1`.

Save record (schema version 5, `CampaignSerializer`):

```
{ format = "IronThroneCampaign", schemaVersion = 5, savedAt, revision, writerSessionId,
  summary = { campaignId, bookmarkId, date, hostHouseId },
  campaign = { campaignId, bookmarkId, seed, rngState, nextArmySerial,
               clock = { date, speed, lastProcessedMonthIndex },
               houses = { [id] = { treasury, rulerId, extinct, ledger, aiNextEvaluationMonth,
                                   armyUpkeepAccrued } },
               provinces = { [id] = { ownerHouseId, occupierHouseId?, development, levies,
                                      garrisonTroops } },
               characters = { [id] = { full character record } },
               relations = { [key] = { score, baseline, cooldowns } },
               armies = { [id] = { houseId, originId, commanderId?, locationId, x, y, cameFrom?,
                                   trip?, fleeing, landedDay?, units, morale, supply, gather,
                                   starving } },
               wars = { [pairKey] = { attacker, defender, goalProvinceId, startDay, battleScore, offers } },
               truces = { [pairKey] = last day }, sieges = { [provinceId] = { realmId, progress } },
               battles = { [provinceId] = { attacker, defender, startDay, attackerLost, defenderLost,
                                            x, y, armies } } } }
```

* **Explicit fields:** every field is written and read explicitly, and type-checked on load.
  `StateInvariants` must pass before a loaded state replaces the live campaign; otherwise the live
  campaign is untouched.
* **Migrations:** `MIGRATIONS[n]` upgrades schema `n` to `n + 1`. A save from a newer schema is
  refused. `MIGRATIONS[1]` adds an empty `armies` set and `nextArmySerial = 1`; it touches only
  top-level keys, because the campaign table is not yet validated. Schema 1 provinces have no
  levy or garrison pools: they load full, sized to the saved development, without a warning. From
  schema 2 on the pools are required. `armyUpkeepAccrued` was added to schema 2 later: a save
  without it loads with 0. `MIGRATIONS[2]` cuts a saved march short before any of the six march
  routes removed with milestone 3. `MIGRATIONS[3]` adds empty wars, truces, battles and sieges.
  `MIGRATIONS[4]` puts every army at its province's castle (half-way legs count as arrived),
  remembers where it was going and marches it there again after the load; one that cannot is
  left idle, with a warning. Builds from before schema 5 cannot read these saves.
* **Content drift:**
  * Entities added to content after a save are initialised from the bookmark, with a warning.
  * Entities that no longer exist make the load fail.
  * Armies are not content: the saved set replaces the bookmark's (empty) one, and an army that
    names an unknown house, province, unit or character makes the load fail.
  * Balance changes: when a retune has lowered a maximum since the save was made, a levy or
    garrison pool above its province's current maximum, or an army's morale or supply above
    `MoraleMax` or `SupplyMax`, is lowered to the maximum with a warning, as
    `Military.processMonth` does in play. Negative or fractional values still fail the load.
  * Redrawn coasts: once the loaded campaign passes the invariants, `fitToMap` puts what the new
    drawing leaves at sea back ashore, with warnings: idle armies to the nearest land of their
    duchy; marches now crossing water re-planned, or halted; voyages not yet sailed cancelled and
    refunded; landings and battles moved to the shore. No schema change.
* **Which slot may be written** (`CampaignStorage`, whose functions are `CampaignHost`'s save and
  load methods): a campaign writes a slot only if it loaded it,
  saved there before, found it empty, or the host confirmed replacing it (`OverwriteRequired`,
  then `OverwriteSave`). Reading save information and failed loads give no such claim. A load
  drops the claims on every other slot.
* **Concurrency:** every write names the revision it expects and uses `UpdateAsync` to check it
  inside the transform. A campaign that last saw revision 3 cannot overwrite revision 4; it gets
  `SaveConflict`, and the next save asks before replacing. A newer revision written by this
  server itself (an attempt that landed although it errored) is not a conflict.
* **Transient failures:** up to 3 attempts, 1 and 2 seconds apart. A request budget check runs
  before each call. Records over 3.5 MB are refused before writing.
* **Fallback:** if DataStores are unreachable (unpublished place, Studio API access off), a
  clearly labelled in-memory backend is used. It round-trips data through JSON exactly like a
  DataStore, but nothing survives a server restart, and the UI says so.
* **Saving triggers:**
  * a manual save (host)
  * an autosave every 300 s, if anything changed
  * the host leaving (into their own slot); if that write cannot happen at once it stays owed,
    and autosave and shutdown retry it; a load waits until it is written (except the loader's own,
    which is dropped: they asked for what is stored)
  * `BindToClose`, after any write in progress, for anything unsaved or owed

  Nothing writes on UI interaction. A failed autosave, leave or shutdown save raises a
  `SaveFailed` event to the host, once per kind of failure (again for a new host), and sets
  their `session.saveFailing`, which marks the host's Campaign button until a save or load
  succeeds.
* **Loading:** a loaded campaign always starts paused. The host is restored to the house they led.

## 8. AI

`AIDirector.processMonth` runs inside the monthly systems:

* At most `MaxEvaluationsPerMonth` houses are evaluated. The start offset rotates monthly so no
  house starves, and AI cost scales with this budget, not with world size.
* Houses led by a connected player are skipped.
* Personality = base personality + the ruler's trait `aiWeights`.
* An evaluation rolls `actChance` on the campaign RNG, then builds candidates:
  * developments, scored by payback
  * envoys, scored by proximity and how bad relations are
* Anything the house cannot afford after its cash reserve is discarded. The best candidate is
  submitted through `CommandProcessor`.
* Adding behaviours means adding candidate generators. The AI does not raise or move armies yet;
  a military generator would pre-validate with the same `Military.check*` functions.

Determinism: the same seed reproduces the same campaign (Scenario G compares two 5-year runs
field by field).

## 9. Client architecture

* `NetClient`: transport. Never throws; failures become results.
* `StateController` + `ReplicaStore`: snapshot + sequenced deltas. `ReplicaStore` is pure and
  unit-tested. It also applies army removals (`removedArmies`), always holds a `campaign.armies`
  table once a snapshot arrived, and offers `army(id)`, `armiesOf(houseId)` and
  `armiesIn(provinceId)` (sorted by id).
* `ActionController`: sends commands with a per-action busy guard, and reports results.
* `UIController`: three ScreenGuis:
  * backdrop
  * main, inside core-UI safe insets
  * overlay, for tooltips

  One `UIScale` fits the 1280×720 design to any screen. Below 1100 virtual pixels of width, a
  compact layout narrows the navigation rail and the panel, which can also be hidden. Each panel
  updates in isolation, so one failing view cannot stop the others.
* `MapController` draws `Data/World/MapData` (outlines, locations). Every
  tunable value of the map lives in `UI/MapConfig`, the one tuning file of the 2D map (framing,
  zoom levels, camera, sea, duchy shades, border weights, label sizes, map mode colours, the
  atlas look and the land palette).
  * Layers inside the map container, bottom to top: `DetailFills`, `Fills`, `PaintedLand`,
    `DragCatcher`, `Canvas`, then the overlay (map modes, legend, zoom buttons).
  * Painted land (Houses and Terrain, past `BorderSwitch`): `UI/PaintedLand` places plain
    ImageLabels in map units, moving and scaling with the canvas. The 8 far pictures are asked
    for at start; close ones once the screen shows `Paint.CloseFrom` (2.2) pixels per map unit,
    those within one picture of the screen, and they are let go beyond one and a half or when
    hidden (each is about 4 MB of texture memory). A picture is shown only after
    `ContentProvider` reports it loaded, so the flat land shows until then and wherever an id is
    missing. Ids are a table by season (`Paint.Season`) and picture name.
    `UI/PaintedBorders` finds the land borders once (`Polygon.borders`: where two duchies'
    outlines run together, never the coast) and shows a dashed or a two-colour line for each
    stretch from who holds its sides, made when first on screen. Offsets of Path2D points are
    whole pixels, so the two colours are rounded apart, not cut to zero.
  * Fills: Roblox GUI has no polygon fill, so `ViewportFrame`s look straight down at flat
    triangles (`UI/FlatTriangles`: two WedgeParts per triangle, full ambient light, so colours
    are exact), one model per sub-territory and special feature, named by its id. Outlines are
    triangulated by `Shared/Util/Polygon` (ear clipping) once at startup.
  * Two layers: `Fills` (seen zoomed out) holds each province's realm colour, or the data mode's;
    `DetailFills` (seen zoomed in) holds its duchy shade, or in the Terrain mode its lore colour
    (`MapConfig.terrainColor`, `featureColor`). A province's realm colour comes from its live
    owner: the owner's `liege` (or itself) against the region's great house.
  * Duchy borders, selection and own-land outlines come from `Polygon.unionOutline`, which joins
    a province's sub-territories by cancelling their shared edges.
  * Tiles: both looks are map-sized frames cut into `MapConfig.Tiles` (4 × 7) viewports, placed
    in scale units. **A tile's camera never moves.** Roblox redraws a `ViewportFrame` late when
    its camera moves, so a camera following the view left the colours trailing behind the borders
    by up to a few hundred pixels while zooming. Panning and zooming now move and stretch the
    frames exactly as the Canvas moves. Tiles also keep each view under Roblox's 1024-pixel
    render limit up to about zoom 3.8 (the painted maps go to 5, where the flat tiles would be
    soft, but they show there only if a picture is missing); tiles off the screen are hidden. The cost is about half
    again as many WedgeParts, because triangles on a tile edge are drawn in both tiles.
  * Canvas: a map-sized frame moved and resized with the view. Its children are placed in scale
    units, so panning and zooming need no per-element work: borders and highlights (`Path2D`,
    constant on-screen width), location icons (`UI/MapIcons`) and realm and duchy names.
    The canvas and the two fill frames get the same whole-pixel position and size.
  * Zoom levels (`MapConfig.Zoom`): every threshold is a multiple of the wide view's zoom, so the
    wide view shows the realms on any screen;
    `MapConfig.blend(relativeZoom)` eases from 0 to 1 across the blend zone (1.25 to 1.6) and
    `MapConfig.level` names the level. Across the zone the realm names fade; past `BorderSwitch`
    the top layer turns transparent (one property per tile) and duchy colours, names and borders
    replace the realms' at once, and hovering lights one duchy. The colours never cross-fade:
    overlapping half-transparent tiles would show as a grid. In the Terrain mode the
    black borders then give way to `KingdomBorders` in the house colours, with a kingdom outline
    and faint fill on hover, and the sea fades to the atlas colour. The data modes keep their
    colours at every zoom. `MapController.zoomLevel()` and `MapController.blend()` report the
    state.
  * Camera: the view is framed by `MapConfig.View.Bounds` (Westeros with a sea margin). The
    **wide view** fills the map area's width; all of Westeros fits its height. The zoom ranges from
    the latter (times `MinZoomFactor`) to `MaxZoom`, or to the Close level where that lies further
    in. `toggleView` ([ ]) switches between the two, remembering where the wide view was. Panels
    laid over the map (the home screen's) are given as insets (`setInsets`): the camera works in
    what is left, so land under a panel can be panned out. Every view change is clamped per axis
    between the two offsets that put the frame's near and far edges on that area's edges. Flights (`flyTo`:
    ease-out cubic, the zoom interpolated in log space, the target clamped first) serve
    `showWide`, `toggleView`, `focusProvince`, `focusStart` (the first view, at
    `Camera.StartZoom`), `focusArmy` and the + / − / [ ] buttons (quick clicks add up); the
    mouse wheel moves a target zoom by `WheelStep` and the view approaches it exponentially,
    keeping the cursor's map point fixed wherever the clamp allows (near the frame's edges the
    view slides instead); the target follows the zoom range when the map area changes size, so
    a glide always arrives. Both run on `RunService.RenderStepped`, connected only while the
    camera moves. A press on the map, a pinch, a new wheel notch or a new flight stops the
    running motion; dragging during a wheel glide moves the glide's anchor with the pointer. A
    pinch zooms about the two-finger midpoint and pans with it, is never a click and clears the
    touch highlight; afterwards the finger still down (whichever lifted first) carries on the
    drag from its next move. When the map area changes size (panel hidden or shown, window
    resized), the map point in the middle stays there; the wide view stays wide and all of
    Westeros stays whole, other zooms are kept.
  * Interaction: hover hit-tests the sub-territories (bounding box, then point in polygon) to
    outline its region, light up its duchy and feed the tooltip; a click selects the sub-territory's
    province through `onSelect`, exactly as the old province markers did.
  * Six map modes: houses, realm, relations, wealth, terrain and military. The terrain mode uses
    the same lore palette as the atlas (also for the special features). The mode buttons are
    named `Mode_<id>`, because "Military" is also a navigation tab.
  * Armies: `UI/ArmyLayer`, mounted by `MapController` through a small surface interface (layer
    factory, scale positions, drag start, army command, hover, selection callback), draws a flag
    per army, the road ahead and the preview of an order, on canvas layers above the labels. Flags
    are placed from the replicated trip (`MovementRules.at`) and `clockView.dayNumber`: on each
    clock update they tween to their point a few days ahead, and snap when paused or after a full
    snapshot. Each flag remembers its house; a full snapshot or a session change rebuilds flags
    whose id now belongs to another house and removes those of armies that no longer exist. Routes
    are Path2D lines, redrawn when the day, the trip or the zoom bucket changes.
  * `UI/MarchBar` plans the march and the voyage with `MovementRules`, shows and previews them and
    sends `MoveArmy`, `MarchTo` or `SailArmy`. A right-click reports the province and point through
    `onCommand`. Move mode ends when the Military tab is left or the panel hidden, and a full
    snapshot clears the selection and the pending order. A press that travelled a few pixels is a
    drag, so releasing it over a flag or a holding icon is not taken as a click on it.
  * `UI/TerrainMarks` returns the terrain marks' triangles; `MapController` draws them once into
    the land tiles, so they cost nothing per frame.
  * Panels redraw only for changes they show: a supply tick (morale and supply only, every few
    days) moves the Military tab's meters in place (`ArmyInfo.structuralKey` tells it apart), so
    a button under the pointer is not destroyed between press and release.
    `UI/ArmyInfo` words orders, arrival estimates and commanders for the map, the Military tab
    (`UI/ArmyPanel`) and the province panel, using the shared `MovementRules`.
* Home screen (`UI/LobbyScreen`): shown while the player leads no house. There is one map:
  `MapController.moveTo` moves it between the home screen and the game screen, and `highlight`
  outlines the house being looked at. A click on land there picks the owner of that province.
* Characters: `UI/CharacterPage` (a modal page; the map ignores the wheel while it is open),
  `UI/CharacterFigure` (a figure of plain parts from `Data/Characters/CharacterLooks` and the house
  colours, in a ViewportFrame; the house crest if it cannot be built) and `UI/Landscape` (the
  opening screen's scenery). All presentation: nothing here is replicated state.
* Avatars: the characters listed in `Data/Characters/CharacterAvatars` are real R15 models. The
  server (`Services/AvatarService`) builds them once from HumanoidDescriptions into the
  `ReplicatedStorage.CharacterAvatars` folder: the rulers at start, anyone else when a client first
  asks (remote `Avatar`, a character id; the service ignores anything that is not a listed avatar or
  is already built). Family members' clothes come from `CharacterAvatars.HouseOutfits`. If an item fails or is left off, the character is built in plain Roblox
  clothes. `UI/CharacterFigure` copies the model into a ViewportFrame with a WorldModel (needed for
  joints and animation) once all of it has arrived (the server puts the part count on it) and its
  meshes and textures have downloaded; until then it shows the house crest and a loading note.
  Built avatars are downloaded ahead.
* 3D scenes (`Data/World/Scenes`): castle models imported in Studio. `Services/SceneService` moves
  them from Workspace to `ReplicatedStorage.Scenes` at start; `UI/SceneViewer`, opened from the
  province panel, copies one into the player's own Workspace with snow under and over it, takes
  the screens out of the way and orbits the camera. Nothing is replicated back.
* `tools/mapgen/generate_map.py` traced the first outline block of `MapData` from the reference
  map; the outlines have since been redrawn to match the painted land, so do not run it again.
  `tools/mapgen/build_sigils.py` regenerates `SigilArt` from `tools/mapgen/sigils/*.py`.

## 10. Diagnostics

`Diagnostics` prints `[IronThrone][Subsystem] message`:
* Content errors stop the server at startup, with one line per problem.
* Command rejections are throttled per key.
* System failures inside a month are logged but do not stall the clock.
* Monthly ledgers and AI decisions can be logged through `GameConfig.Debug`.

## 11. Future expansion contract

Each long-term feature, and where it attaches without replacing the foundation:

| Feature | Extension point |
|---|---|
| More houses, provinces, bookmarks, maps | Data files only; `ContentValidator` checks them; saves initialise added content from the bookmark |
| Characters, births, deaths, marriages, inheritance | `CampaignState.characters` is already state-owned and saved in full; add daily/monthly systems and commands; succession rules as data |
| Titles, vassals, claims, governments | New `titles` collection in state + `TitleDefinitions`; houses keep identity; a schema migration |
| Treaties (alliances, NAPs, marriages, war) | Attach to the symmetric `RelationState` record per pair; commands follow the `check*`/`apply*` pattern |
| Character opinions, traits, secrets, schemes | Directional opinion store separate from house relations; schemes as state entities advanced by a daily system |
| War, battles, sieges, peace | Armies, levies, garrisons, movement and supply exist (`Military`); unit stats already carry counters, siege damage and terrain, region and situation multipliers; `occupierHouseId` separates occupation from ownership; battles and sieges become further daily systems after `Military.processDay`; military AI is a new candidate generator |
| Buildings, trade, deeper economy | `EconomyRules.computeHouseBudget` takes per-province lines; add modifiers there. Levy and garrison maximums: `MilitaryRules.poolModifiers(province)` (identity today) feeds every pool maximum through `provinceLevyMax`/`provinceGarrisonMax`, so buildings that raise levies or garrisons change only that function |
| Smarter AI | Add candidate generators to `AIDirector`; evaluation budget already bounded |
| Hidden information | `Snapshot` builds every view per viewer; filter there |
| Persistent shared campaigns | Repository and serializer are campaign-shaped; add campaign-keyed slots and session locks (Phase 9) |
