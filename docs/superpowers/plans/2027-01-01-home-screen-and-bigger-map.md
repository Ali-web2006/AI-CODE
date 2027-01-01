# Home screen, character pages and bigger map: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Executed inline, in
> order, test first. Steps use checkbox (`- [ ]`) syntax.

**Goal:** a home screen that opens on your lord and picks houses on the real map, a page for every
character, and a map that opens filling the screen's width.

**Architecture:** one new server command (`NewGame`); everything else is presentation. The one
`MapController` is moved between the home screen and the game screen. Figures and landscapes are
plain parts built in code and shown in ViewportFrames.

**Tech Stack:** strict Luau, Rojo, Lune tests, `./scripts/verify.sh`.

**Spec:** `docs/superpowers/specs/2026-12-31-home-screen-and-bigger-map-design.md`

## Global Constraints

- Server-authoritative. The client only asks.
- No external assets: Roblox parts, built-in fonts, our own vector crests. Original looks; no show
  actors or costumes.
- Economy, armies, diplomacy, the 10 houses and 34 duchies don't change. No save schema change.
- One map instance. Work branch `claude/nice-galileo-wslw3i`; nothing merged to `main`.

## Review Focus

1. New game while a save or load is under way: refused, nothing changes. (Task 1)
2. New game while a departed player's progress can't be written: refused, nothing changes. (Task 1)
3. New game after the host had loaded their save: the claim is gone, so autosave can't replace it. (Task 1)
4. A save made while its host sat in the lobby: the opening screen still has their last lord. (Task 1)
5. A window tall enough that the wide view and all of Westeros are the same: [ ] does no harm. (Task 4)

---

### Task 1: New game (server)

**Files:** `Shared/Net/Protocol.luau`, `App/CampaignHost.luau`, `App/CampaignStorage.luau`,
`Shared/Text/EventText.luau`. Test: `tests/specs/p_new_game.spec.luau`.

**Produces:** command `NewGame { confirm: boolean }`; result code `ConfirmRequired` with
`data.others`; event `NewGame`. The host remembers the house each user last led, and writes it into
the save summary when they save from the lobby.

- [ ] Tests, seen failing: restarts at 1 January 297 AC paused, with starting treasuries and no
  house led; the stored save is byte-for-byte unchanged, also after play and autosave
  (`OverwriteRequired`); guest `NotAuthorized`; with another player `ConfirmRequired` and nothing
  changes, then `confirm = true` releases everyone; Review Focus 1-4; missing `confirm` is
  `InvalidPayload`.
- [ ] Implement; tests pass; commit.

### Task 2: Looks and 3D figures

**Files:** create `Shared/Data/Characters/CharacterLooks.luau`, `UI/CharacterFigure.luau`; add
`difficulty` to `HouseDefinitions`/`GameTypes`. Tests: `tests/specs/q_characters.spec.luau`,
`tests/ui_smoke.luau`.

**Produces:** `CharacterLooks[id] = { build, hair, hairColor, beard, skin }`;
`CharacterFigure.model(character, now): Model`;
`CharacterFigure.view(character, now, props): GuiObject` (the house crest if the model fails).

- [ ] Tests, seen failing: every bookmark character has a look with known values, no extras; beards
  only on men of 16 or more; difficulty lists match the design and rank by starting net income; each
  character builds a model with head, torso, two arms and two legs; children are shorter; a broken
  look shows the crest.
- [ ] Implement; tests pass; commit.

### Task 3: Character pages

**Files:** create `UI/CharacterPage.luau`; `Shared/Rules/CharacterRules.luau`, `UI/UIContext.luau`,
`UI/RealmPanel.luau`, `UI/ArmyPanel.luau`, `Controllers/UIController.luau`.

**Produces:** `CharacterRules.childrenOf(characters, id)` (oldest first);
`CharacterPage.mount(parent, ctx) -> { open(id), close(), isOpen() }`; `ctx.showCharacter(id)`.

- [ ] Tests, seen failing: every character's page opens with name, house, six skills; the dead show
  their year; parents, spouse and children are links that open; pages open from the Realm tab and an
  army's commander.
- [ ] Implement; tests pass; commit.

### Task 4: Bigger map

**Files:** `UI/MapConfig.luau`, `Controllers/MapController.luau`.

**Produces:** zoom levels and castle thresholds as multiples of the wide (fill-width) view;
`StartZoom = 1`; `MapController.toggleView()`, `showWide(point?)`. `FitMode` goes.

- [ ] Tests, seen failing: first view is the wide view on the seat, realms shown; [ ] goes to all of
  Westeros and back; wide view has no castle names, duchy view does; no duchy names collide at the
  lowest duchy zoom; resize keeps wide wide; Review Focus 5.
- [ ] Implement; update the old camera checks to the new numbers; tests pass; commit.

### Task 5: Home screen

**Files:** rewrite `UI/LobbyScreen.luau`; create `UI/Landscape.luau`; `MapController`
(`moveTo(parent, home)`, `setInsets(l, t, r, b)`, `highlight(houseId?)`), `UIController`,
`UIContext` (`isPhone`).

- [ ] Tests, seen failing: host with a save sees the lord, Continue and New game; guests and hosts
  without a save see the map table; Continue loads; New game confirms when others are in; the one
  map is on the home screen; clicking the Dreadfort picks Bolton, the Twins Frey; ten crests; a
  taken house names its player and can't be led; save details and players are shown; no `UIPadding`
  directly inside a scrolling frame; on a phone-sized window the panel sits at the bottom.
- [ ] Implement; tests pass; commit.

### Task 6: Crests, title, documents, delivery

- [ ] `UI.shield` draws `SigilView`; title "Iron Throne"; tests; commit.
- [ ] Update ARCHITECTURE, GAME_DESIGN, TEST_PLAN, ASSETS, README; `./scripts/verify.sh`; review the
  whole diff against the spec; push; build the `.rbxl`; write the Studio test list.
