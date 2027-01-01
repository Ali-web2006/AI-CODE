# Development roadmap

Proposed on 31 December 2026 from the [audit](IRON_THRONE_MASTER_AUDIT.md). It takes effect when
you approve it; [PHASES.md](PHASES.md) stays as the record of what was built and the older plan.

Status words: planned, in progress, implemented, tested, Studio verified, completed. A milestone
is completed only after your Studio check.

## Order, and why it differs from your list

Your order was: foundation, living AI, characters, feudal, diplomacy, military, 3D slice. This plan
keeps it with one change: **a thin layer of war and consequences comes before the living AI.** The
AI today has two actions, develop and send an envoy. Smarter choosing between those would not make
the world feel alive; it needs things to do that matter.

| # | Milestone | Depends on | Replaces in the old plan | Status |
|---|---|---|---|---|
| M1 | Save safety | none | | Implemented and tested; Studio check pending |
| M2 | Military and economy integrity | M1 | | Completed (Studio check passed) |
| M3 | A map that tells the truth | decision D2 | | Implemented and tested; Studio check pending |
| M4 | War and consequences (auto-resolved) | M2, M3 | Armies Phase 2 | Implemented and tested; Studio check pending |
| M5 | Living-world AI | M4 | Armies Phase 4 | Partly built: computer houses start wars |
| M6 | Characters and dynasties | M4 (death-safe saves) | Phase 6 | Planned |
| M7 | Feudal hierarchy | M6 | Phase 7 | Planned |
| M8 | Diplomacy and intrigue depth | M7 | Phase 8 | Planned |
| M9 | 3D battle vertical slice | M4, M6 | | Planned |
| M10 | Advanced war: sieges, raiding, fleets, resources and buildings | M9 | Armies Phases 3 and 5 | Planned |
| M11 | 3D environments and asset pipeline | M9 | | Planned |
| M12 | Content, multiplayer, optimisation | all | Phases 9, 10 | Planned |

The two-level political map you sent references for (solid realms zoomed out, named duchies
zoomed in) is implemented on the current shapes.

**Director's decisions, 1 January 2027.** The map keeps Westeros's shape as in the lore: the
coastline and outline are not redrawn, and any duchy or border work stays inside them. The game is
free to play; money comes only from cosmetics and game passes.

Still owed to it when rebellions arrive (the war milestones): vassals are fixed in
`HouseDefinitions.liege`, so a vassal in revolt cannot yet show as its own colour. `liege` then
has to become campaign state.

**Built ahead of M3 at the director's request** (design:
[superpowers/specs](superpowers/specs/2026-12-31-home-screen-and-bigger-map-design.md)): the new
home screen, character pages with 3D figures, New game and the wide map view. All 52
characters are R15 avatars (rulers accepted by the director; the family, batch 2, to be checked in
Studio).
The design's later steps, in its order: a 3D test of Winterfell and Sunspear; a duchy chart and
about 60 duchies inside the current outline; 3D Westeros with castles; marriage, children, death and heirs;
loyalty between lords, then war. Their place against M3-M9 is not yet decided.

Map upgrade Parts B-D (settlements, terrain art, panels) are a visual track that can run beside M4
onwards, **after M3** (decision D1). Decide the liege and title data shape before M5, so the AI is
not built on "owner equals ruler of everything".

## M1 Save safety

**Objective.** No ordinary action can lose or overwrite a saved campaign without the player
choosing it, and failures are visible.

**Dependencies.** None. Approval of decision D4.

**Requirements.**
- A running campaign may write a slot only after that host loaded it, or confirmed overwriting it.
  A player with no save can be saved at once.
- A change of host never writes into a slot the new host has not loaded or confirmed.
- The campaign is saved when the last player leaves, whatever order Roblox fires events in.
- Reading save information and failed loads change nothing.
- A failed save tells the host.
- Changes made during a write stay unsaved until written.

**Plan.** Write the failing tests first. Then track, in `CampaignHost`, which user's slot the live
campaign is bound to; stop `CampaignRepository` adopting revisions on reads; save from
`playerLeft`; add an overwrite confirmation and a save-failed notice.

**Files expected to change.** `ServerScriptService/App/CampaignHost.luau`,
`App/CampaignRepository.luau`, `Services/CampaignService.luau`, `Services/PersistenceService.luau`,
`Shared/Net/Protocol.luau`, `Shared/Text/EventText.luau`, `UI/CampaignMenu.luau`,
`UI/LobbyScreen.luau`, `tests/specs/m_save_safety.spec.luau` (new), `tests/ui_smoke.luau`, and the
persistence text in `docs/ARCHITECTURE.md`.

**Tests required** (headless, each seen failing before the fix):
1. Stored save, new campaign, autosave: the stored save is unchanged.
2. Host changes to a player with their own save: it is unchanged.
3. Last player leaves with unsaved changes: they are saved.
4. Another server writes, this one reads save info then saves: conflict, not overwrite.
5. Load is rejected, autosave runs: the slot is unchanged.
6. Autosave fails: the host receives a message.
7. A command during a write: the campaign is still marked unsaved.
8. Adapter boot test with fake services: the production store is used only outside Studio, remote
   arguments arrive in order, the heartbeat sends updates, shutdown saves.

**Acceptance criteria.** The eight tests pass, all existing checks pass, and the Studio check
passes.

**Studio check (you).** With API access enabled: save; stop; start and, without loading, wait six
minutes; restart and load: the first save is intact. Then make a change, stop within a minute, and
load: the change is there.

**Risks.** Autosave no longer starts by itself for a new campaign over an old save, so the notice
must be obvious. DataStore behaviour cannot be tested headlessly.

## M2 Military and economy integrity

**Objective.** Men and gold are finite. **Requirements:** levies under arms count against the pool;
unpaid armies desert or lose morale; disbanded men march home or are only returned from home
ground; one position rule for a marching army; idle commanders fill leaderless armies.
**Files:** `Military`, `CampaignState`, `EconomyRules`, save format if positions or home provinces
are stored. **Tests:** conservation over long raising loops; disband abroad and at sea.
**Acceptance:** the audit's probes can no longer create men. **Risk:** rebalancing; old saves need
a migration.

## M3 A map that tells the truth

**Objective.** One territory model: what is drawn is what armies can cross and who owns it.
**Requirements:** geometry matches adjacency; house colours and borders follow live ownership, with
occupation shown; province borders visible; one house colour table. **Files:** `MapData`,
`generate_map.py` or a new generator, `MapController`, map tests. **Tests:** geometry against
adjacency; ownership change redraws. **Acceptance:** no mismatched pairs; a transferred province
changes on the default view. **Constraint:** the coastline and outline stay as they are; a mismatch
is fixed in the march routes or the internal borders. **Risk:** moving internal borders or seats
changes march times, which come from map positions.

**Done (1 January 2027).** No outline moved. Eleven march routes added and six removed to match the
drawn borders; five borders are mountains that cannot be crossed, drawn heavily; Crackclaw Point
is Duskendale's, and the land at the Boneway's mouth is Yronwood's. Saves moved to schema 3. Still
With M4: occupied land shows the occupier's colour and outline, and captured land keeps a realm
border of its own (the traced realm borders themselves stay where they are). `MapData.houses`
keeps its own palette for the map generator.

## M4 War and consequences

**Objective.** Hostility has effects. **Requirements:** war state per house pair (declare, reason,
goal, peace); contact between armies; a deterministic battle resolver taking `BattleSetup` and
returning `BattleResult`; casualties, retreat, commander fate, occupation; relations gate what
houses may do; saves survive death. **Tests:** see [TEST_COVERAGE.md](TEST_COVERAGE.md).
**Acceptance:** a declared war can be fought, won and ended, and changes the map. **Risk:** the
largest campaign change so far; split it into war state, contact, resolver, occupation.

**Done (1 January 2027).** Rules in [GAME_DESIGN.md](GAME_DESIGN.md#war-sharedruleswarrulesluau-and-battlerulesluau-constants-in-gameconfigwar). Computer houses fight the wars declared
on them; starting them came with M5's first part. Saves moved to schema 4. Still owed: ruler death and succession
(M6), walls and starvation in sieges.

**Free movement (director's request, 1 January 2027).** Lanes replaced: armies march anywhere on
land, meet and fight on the road, gate castles block, and sea voyages are a separate order
(docs/superpowers/plans/2027-01-01-free-movement.md). Studio check pending.

## M5 Living-world AI

**Objective.** Houses act on goals, threats and memory, raise armies, make war and peace, and
accept or refuse offers, by the same commands as players. **Tests:** long all-AI runs that assert
reactions. **Acceptance:** in a 20-year run houses with different circumstances do visibly
different things. **Risk:** tuning; runaway winners.

**First part done (1 January 2027).** Computer realm heads start wars on old enemies when their
ruler's temper and purse allow ([rules](GAME_DESIGN.md#war-sharedruleswarrulesluau-and-battlerulesluau-constants-in-gameconfigwar)); a realm already badly reduced is left alone. Still to do:
goals and memory, threats, alliances and other offers to accept or refuse.

## Later milestones

M6-M12 follow your specification; each gets this same outline when it is next. Two points to carry:
M9 needs your answers on the player character, the clock during battles, men per soldier and the
server model ([architecture](ARCHITECTURE_OVERVIEW.md#3d-battles)); M11 starts by proving one asset
through Meshy, Blender and Studio before making more.
