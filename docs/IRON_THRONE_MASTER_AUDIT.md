# Iron Throne: master audit (Phase Zero)

Audited commit `3767a3e` on 31 December 2026. Detail lives in the other documents:
[systems inventory](CURRENT_SYSTEMS_INVENTORY.md) · [technical debt](TECHNICAL_DEBT.md) ·
[test coverage](TEST_COVERAGE.md) · [roadmap](DEVELOPMENT_ROADMAP.md) ·
[architecture](ARCHITECTURE_OVERVIEW.md).

**How to read "verified".** Everything called verified here was run headlessly (tests or probe
scripts) in a cloud container. **Nothing in this project has a recorded Roblox Studio result.**
Studio was not connected for this audit.

## Project health

The engineering base is good. The strategy game on top of it is still a thin first layer, and a few
defects would hurt real players.

| Area | Health | In one line |
|---|---|---|
| Code structure and server authority | Good | Clean layers, one validated command path for players and AI, deterministic |
| Automated checks | Good for the simulation, weak elsewhere | All pass; live-server code and multiplayer sync are barely tested |
| Saving | **Broken** | Ordinary play can overwrite or lose a campaign |
| Economy | Weak | Bookkeeping is correct; debt has no consequence and gold piles up |
| Military | Weak | Armies move and cost upkeep, but manpower is unlimited and nothing can fight |
| Diplomacy | Weak | Relation scores change nothing outside the AI's envoy choice |
| House AI | Weak | Develops and sends envoys; never raises an army or reacts to a threat |
| Characters, dynasties, feudal order | Missing | Characters are static records; all ten houses are sovereign |
| Strategic map | Mixed | Smooth and crisp headlessly, but it contradicts the march routes and ignores ownership in its main view |
| 3D battles | Missing | No war state, no contact, no battle contract yet |
| Studio verification | Not done | Every manual procedure is still open |

## Critical problems

Each was confirmed a second time, by rerunning its probe or reading the code.

1. **Saves can be destroyed or lost.** *(Fixed in M1; awaiting your Studio check.)* Starting a new campaign without loading lets the first
   autosave replace the previous one. A change of host can write one player's campaign over
   another's. The last player leaving does not save. A failed load is followed by an overwrite.
   Players are told nothing.
2. **Armies are unlimited.** Levies refill while the men are still under arms. In a probe that
   raised every levy monthly for 20 years, Stark went from 33,350 to 670,910 men while 136,873
   gold in debt, with full morale and supply.
3. **Disbanding teleports men home** and resets morale and supply, from anywhere, including at sea.
4. **The map contradicts the game.** 18 province pairs share a drawn border that armies cannot
   cross, 7 march links join provinces that do not touch, and most of Dragonstone is drawn on the
   mainland. The default "Houses" view never changes when ownership changes.
5. **Diplomacy does nothing** (your report is correct). No economy, army or movement code reads a
   relation score; it only steers whom the AI sends envoys to.
6. **Live-server code is untested.** A bug that made Studio write to the production save store
   would pass every check.
7. **A character's death would make the save unloadable** (ruler or army commander). Nothing kills
   anyone yet, so this blocks battles and succession.

## Where the project conflicts with the vision

| The vision asks | The project does |
|---|---|
| Borders that follow conquest, one territory model | Main view colours and borders come from fixed map data (`MapData`), separate from live ownership; house colours are defined twice and differ |
| A world that moves without the player | Only development and envoys happen |
| No endless recruitment without income | Recruitment never checks gold |
| Characters and feudal politics that matter | No death, succession, lieges or titles; the king commands nobody |
| Meaningful diplomacy | One action, no answer, no consequence |
| Original content (needed for monetisation) | Westeros names and houses belong to George R. R. Martin and HBO; the coastline was traced from a supplied image whose rights are unknown; no licence file; the GitHub repository is public. This is a risk flag, not legal advice |

The older plan in [PHASES.md](PHASES.md) also orders the work differently (battles, raiding, AI,
then characters in phase 6). The roadmap reconciles the two.

## Preserve

- The check-then-apply command pipeline, with the acting house taken from the server session.
- Pure rule modules, central config, seeded randomness.
- Data tables for houses, provinces, characters and units; the content validator.
- The serializer with migrations and invariant checks; the change journal and replication protocol.
- The headless harness and 126 scenario tests.
- `MapConfig` as the one map tuning file, the camera, and the army token layer.
- Player-facing text kept apart from simulation; disabled buttons that explain why.

## Redesign (not rewrite)

| What | Why |
|---|---|
| Which campaign may write which save slot | Critical problem 1 |
| Manpower accounting and disbanding | Problems 2 and 3 |
| Where a marching army is | It counts as "at home" for contact and "at the destination" for supply |
| Territory geometry and ownership drawing | Problem 4 |
| Diplomacy as state with offers, answers and consequences | Problem 5 |
| AI inputs: goals, threat, memory, one scoring scale | It knows too little to decide anything interesting |

## 3D battle readiness

The architecture can carry it: armies already hold men per unit type, provinces have terrain, and
the simulation is deterministic. It cannot start until the campaign has war, contact, a battle
lock, casualty and commander outcomes, and a battle-result contract with a text-only resolver. See
[ARCHITECTURE_OVERVIEW.md](ARCHITECTURE_OVERVIEW.md#3d-battles).

## Tools and integrations

| Tool | State | Use for this project |
|---|---|---|
| Superpowers 7.1.0 | Available | Planning, test-first work, review; parallel auditors were used here |
| Ponytail 5.4.0 | Active | Keeps code changes small. It has no asset or visual abilities, so it is not part of the art pipeline |
| Meshy 0.6.0 | Skills only | Command-line tool not installed or signed in. Not needed before the 3D slice |
| Higgsfield | Connected | Concept images, video, 3D generation, hosted Blender scenes. Spends credits; not needed yet |
| Blender | No local install | Only through Higgsfield (untested) |
| Obsidian | Not available | No vault is visible. These documents are plain Markdown: in Obsidian choose "Open folder as vault" on the repository's `docs` folder, or copy them into your vault |
| Roblox Studio | Not connected | Manual steps are listed in [TEST_COVERAGE.md](TEST_COVERAGE.md#studio-checks-for-you) |
| GitHub | Works (`gh api`) | Commits and pushes |

## Decisions for you

| # | Decision | Recommendation |
|---|---|---|
| D1 | Continue map upgrade Parts B-D now? | Pause until the map matches march routes; 150-250 settlements placed on the current shapes would need redoing |
| D2 | Patch the traced coastline, or draw an original one | Draw original province shapes from data: it fixes rights, adjacency and Dragonstone together |
| D3 | Keep Westeros names if you will sell the game | Decide before adding more content. Names are in data tables, so renaming is feasible now |
| D4 | Autosave when a new campaign would replace a save | Never, until the host confirms the overwrite |
| D5 | Make the GitHub repository private | Yes |

Battle questions (which character you play, the clock during a battle, men per soldier, server
model) can wait until the war milestone.

## Recommended first milestone

**M1: saves can never be lost or silently overwritten.** It is the only defect that destroys what a
player already has, it is contained in a few server files, and every later feature adds more save
data. Full scope, tests and acceptance criteria are in
[DEVELOPMENT_ROADMAP.md](DEVELOPMENT_ROADMAP.md#m1-save-safety).
