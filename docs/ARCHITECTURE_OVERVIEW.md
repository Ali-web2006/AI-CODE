# Architecture overview

A short map for planning. The full description is [ARCHITECTURE.md](ARCHITECTURE.md); the audit
found it mostly accurate (exceptions in [TECHNICAL_DEBT.md](TECHNICAL_DEBT.md#low)).

## Shape

```
StarterPlayerScripts (client, ~7,900 lines)
  Controllers: Net -> State/ReplicaStore -> UI, Map        presentation only
ReplicatedStorage/Shared (~4,500 lines)
  Config · Types · Data tables · pure Rules · Protocol · Text
ServerScriptService (~6,100 lines)
  Services    Roblox adapters (remotes, heartbeat, DataStore)     untested
  App         sessions, routing, save slots, serializer
  Simulation  state, commands, daily and monthly systems, AI      deterministic
tests (~5,700 lines)  ·  tools (~2,200 lines)
```

A request goes: client, remote, rate limit and payload check, command (`check` then `apply`, with
the house taken from the session), change journal, per-player update. AI houses use the same
commands. Daily: movement and supply. Monthly: economy, military refill, diplomacy, AI.

## Where new systems plug in

| Need | Existing seam |
|---|---|
| New AI actions | Candidate generators in `AIDirector.candidates`; `check*` functions for pre-validation |
| New daily or monthly rules | The system order in `Simulation` |
| War and treaties | The one record per house pair in the diplomacy state |
| New saved data | `CampaignSerializer` migrations (format version 2 today) |
| Fog of war | `Snapshot`, the single place views are built |
| Buildings | `MilitaryRules.poolModifiers` and the budget lines |

## Structural weak points

1. Territory is described twice (`ProvinceDefinitions` adjacency and `MapData` shapes) with nothing
   checking they agree.
2. "Owner" means sovereign everywhere; there is no title or liege layer.
3. The live campaign is not tied to a save slot.
4. Large modules: `MapController` 1,746 lines, `Military` 996, `CampaignHost` 654. Split them when
   next changed, not before.

## Scale

Lune measurements, not Roblox. Today: save 25 KB, first snapshot 49 KB per player, 13 KB/s at top
speed with no armies.

| | 500 characters | 2,000 | 5,000 |
|---|---|---|---|
| Save (DataStore limit 4 MB) | 204 KB | 712 KB | 1.7 MB |
| Full snapshot per player | 245 KB | 809 KB | 1.9 MB |

Bandwidth and per-army cost (TD-12, TD-13) will bite before save size.

## 3D battles

The campaign must stay the authority. A battle reads a `BattleSetup` and returns a `BattleResult`
that the server validates and applies once. Roblox physics is not deterministic, so a fought battle
is an outside input, and each battle gets its own seed.

**Missing before any 3D work, in order:**
1. Fix manpower, disbanding, saves and death handling (M1, M2).
2. War state and a contact and position model (M2, M4).
3. Save data for battle lock, wounded, experience, character status and captor (M4).
4. The setup and result contract with a text-only resolver, also used for AI fights, disconnects
   and crashes (M4).
5. An apply-result command keyed by battle id: survivors never exceed participants.
6. A session with a timeout that falls back to the resolver (M9).

**Already in place:** men per unit type, terrain and holding per province, unit data with counters,
characters with martial and prowess.

**Also needed:** `Players.CharacterAutoLoads` is off today; battlefields do not exist; a
10,800-man army must be shown as hundreds of soldiers, each standing for many.

**Server choice** (platform knowledge, not tested):

| Option | For | Against |
|---|---|---|
| Same server | State stays in memory, no handover | Shares processing and bandwidth with the campaign |
| Reserved server with teleport and MemoryStore | Isolation, full budget | Teleport failures, not testable in Studio, the campaign server may close, needs duplicate-proof results. Send only a battle id: clients can tamper with teleport data |

Recommended: the same server for the first slice, behind the setup and result boundary so it can
move later.
