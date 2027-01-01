# Iron Throne: new home screen and bigger map

Approved by the director. Source: <https://claude.ai/artifact/1PNKezZ2msEAnvf1yXpEuw> (31 December 2026).
Build before roadmap milestone M3.

## What this build gives you

The first thing you see is your lord, not a list of houses. The map fills the screen, and all 52
characters get a page of their own.

Today the home screen is a grid of cards with letters for crests, and its right-hand panel is cut
off. The characters already have traits, skills and families, but they only appear as lines of text.
This is the first step towards a Westeros you can zoom into and see in 3D.

## The screens

1. **Opening screen.** The lord from your last save stands in front of a landscape from his region:
   snow, sand, green hills and so on. The buttons are Continue and New game. Guests, and hosts with
   no save, go straight to the map table.
2. **Map table.** The big map of Westeros. Click any land to pick the house that holds it. All ten
   crests sit along the bottom, so small houses like Frey and Bolton are easy to find. Houses led by
   another player show that player's name and can't be picked.
3. **House panel.** The map glides to the house's seat. A panel shows the lord in 3D, the crest,
   family, lands, gold, income, men and difficulty. Lead this house starts the game.

The save details and the list of players stay on the home screen, and nothing is cut off at the edge.

**New game has to be built.** Today, picking a house joins whatever campaign is already running,
even one that is years in. New game restarts at 1 January 297 AC. Only the host can use it, it asks
first if other players are in the game, and it leaves the old save alone until the host chooses to
replace it.

## Lords in 3D and character pages

- **Looks:** every character is built from Roblox's standard character parts, set by age, sex,
  build, hair and beard, and dressed in house colours. The designs are original, not copies of the
  show's actors or costumes.
- **Pages:** each page shows the 3D figure, age, house, culture, faith, six skills, traits, parents,
  spouse and children. Clicking a relative opens their page.
- **Where they open:** from the house panel, the Realm tab and an army's commander.
- **The dead:** characters who died before the game starts have a page too, marked with the year
  they died.
- **If a figure can't load:** the house crest shows in its place, so the screen is never empty.

## The bigger map in the game

The map opens filling the width of the screen, centred on your seat. On a wide computer screen that
is about 3.5 times bigger than the whole-map view.

- Drag up and down to move between the North and Dorne.
- The wide view shows each realm in one colour with a large name. Scrolling closer shows the duchies.
- The [ ] button shows all of Westeros at once. Pressing it again goes back to the wide view.
- Castle icons and names are re-tuned so the wide view isn't crowded.

## What stays the same, and what waits

The economy, armies, diplomacy, the ten houses and the 34 duchies don't change in this build.
Existing saves still load.

These come later, in this order:

1. A small 3D test: Winterfell in snow and Sunspear in desert, seen from above and around.
2. A chart of every duchy, its lord and its lord paramount, then the map redrawn from it with about
   60 duchies.
3. All of Westeros in 3D, with each house's castle behind its lord on the opening screen.
4. Marriage, children, death and heirs.
5. Loyalty between lords, then war.

## Approaches

| Way to build it | Good | Trade-off |
|---|---|---|
| Castle scene only | Looks the best | Needs ten castles before it is finished |
| Map table only | Needs no castles, and teaches where each house is | Less like stepping into Westeros |
| Both, map table first (picked) | Playable now, and the castles slot in later | The opening screen changes twice |

The home screen uses the game's own map instead of a second copy. When the borders are redrawn
later, both places change together.

## How we'll know it works

All existing automatic checks pass. New ones cover these rules: New game starts at 1 January 297 AC,
never touches the old save, and is refused for guests; a taken house can't be picked; every
character has a look and a page.

The 3D figures can only be judged in Roblox Studio, so these are checked by hand:

- [ ] The opening screen shows the lord from the last save
- [ ] New game starts in 297 AC, and Continue still loads the old save
- [ ] Clicking the Dreadfort's land picks Bolton, and the Twins picks Frey
- [ ] A relative's page opens from another character's page
- [ ] The map fills the width, drags smoothly, and [ ] shows all of Westeros
- [ ] Nothing is cut off on a computer screen or on a phone in Studio's device view
- [ ] Output has no red lines

## Choices to check

Filled in without being asked for (approved with the design):

- **Difficulty** comes from starting income. Easy: Tyrell, Lannister, Baratheon. Medium: Stark,
  Arryn, Tully, Martell. Hard: Frey, Greyjoy, Bolton.
- **Title** reads "Iron Throne", without "Local Test".
- **Phones:** the house panel slides up from the bottom instead of sitting on the right.
- **Names:** the Westeros names stay.

## Added by the director with the approval (from the code)

- There is no way to start a new campaign. `SelectHouse` joins the running one. Add a host-only New
  game command that restarts at 1 January 297 AC, asks first if other players are in, and never
  touches the old save.
- Reuse the one map (`MapController`) on the home screen. Don't make a second copy.
- `FitMode = "fill"` on its own removes the whole-map view, and the zoom levels, `StartZoom` and
  castle labels are all tuned to the old view. Retune them, and make [ ] switch between the wide
  view and all of Westeros.
- Use the drawn crests (`SigilView`), not the letter shields.
- Fix the home screen's right panel, which is cut off at the edge.
- Build the lords from Roblox's standard character parts, with original looks. Don't copy the show's
  actors or costumes.
