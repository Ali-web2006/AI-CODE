# Free movement (replaces lane travel)

The director's request of 1 January 2027, with five pictures: armies march anywhere on land;
sea travel is a separate, deliberate choice. Do not add counties, kingdoms or alliances.

## Requirements (verbatim points)

1. Armies have a real position and march to any point on land, on a hidden grid built from the map
   shapes. Terrain sets the speed, roads are faster. Travel times stay close to today's.
2. Mountain barriers stay closed; also the corner touches moat_cailin–seagard and
   highgarden–kingsgrave.
3. `locationId` stays the duchy the army stands in. Sieges start only at the castle.
4. An enemy army cannot pass Moat Cailin, the Twins, the Bloody Gate, Kingsgrave or Yronwood until
   it takes the castle. It can go back the way it came.
5. Enemy armies that come close fight, even while marching.
6. Never board ships automatically. Land is the default; "Go by sea" shows days, gold and ships first.
7. Sea trips are load, sail, unload: 5 days at a friendly port, 10 on other coasts, 1 gold per 1,000
   men, 25% weaker for 10 days after landing. Port cities and island castles are ports. Islands never
   trap an army.
8. Computer houses follow the same rules and sail only when land is blocked or much longer.
9. Map: no lane lines; solid arrow marching, dashed blue sailing, house flags, gold rings on gate
   castles, a bottom bar (days, gold, ships, gate in the way), light mountain, tree, marsh and sand
   marks, paler North, sandy Dorne, without slowing phones.
10. Outline and borders unchanged. Old saves load.

Pictured times: Lannisport→King's Landing about 44 days, Winterfell→Riverrun about 70,
Sunspear→King's Landing about 82 on foot or 5+26+5 by sea, Pyke→Deepwood Motte 5+32+10+6.
Today's (lanes): 39, 56, 82, sea 28; Pyke→Wolfswood sail 24.
New (each house's own levy): 39, 61, 73 on foot, 5+27+5 by sea; Pyke→Wolfswood 5+25+10+11.

## Rulings (mine; tell the director)

* Grid: 10 map units per cell, built on first use from `MapData` by both server and client.
* Gates block only a realm at war with the gate's holder. At peace you pass. The picture's "make a
  deal" is, today, "make peace".
* A port is a `port` holding, a coastal city, or an island castle; friendly means its holder is not
  at war with the mover. Loading at the port means within castle range of it.
* Islands: an army on an island may always sail, even with no free ships or gold ("fishing boats"),
  at double loading time.
* Right-click still marches by land. "Move…" then a click opens the bar with March / Go by sea.
* Sea fare is paid with the order and refunded if cancelled before sailing.
* Contact distance 16, castle range 14, merge range 20 (map units).
* A route blocked by a gate is refused, naming the gate, rather than marched part-way.
* A voyage embarks nearer the start than the goal and lands nearer the goal (by march time), so
  "by sea" never means loading and unloading on one beach. Lannisport to King's Landing by sea is
  therefore 81 days round Dorne.

## Order of work (tick when committed)

- [x] War on a player pauses (solo) or slows (multiplayer), with a notice.
- [x] `Rules/MapGrid` (grid, barriers, roads, land and sea paths) with tests and calibration.
- [x] Server: positions and trips (`Simulation/Movement`), contact battles and castle sieges
      (`War`), gates, sea trips (`SailArmy`), islands, AI (`WarAI`), save schema 5; all specs pass
      (243).
- [x] Client: arrows, dashes, flags, gate rings, bottom bar, Go by sea, marks, colours.
- [x] 20-year campaigns rerun (seeds 1, 7, 99, 11, 2024: 2–4 wars each, all ended in peace, no
      broken rules), docs, verify, .rbxl and a short test list.
