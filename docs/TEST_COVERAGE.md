# Test coverage

## Results at the audit (commit `3767a3e`)

Since M2 and the two-level map: 244 scenario tests (A-S) pass, the server's services are tested
with stand-ins for Roblox (`n_adapters.spec.luau`), and save safety and army integrity have their
own scenarios.

`./scripts/verify.sh` passes in a fresh container:

| Check | Result |
|---|---|
| Compile | 113 files, 0 failures |
| Scenario tests (`tests/specs` a-l) | 126 passed, 0 failed |
| Selene | 0 errors, 0 warnings |
| Rojo build and place check | pass |
| UI smoke test (real client code against the real server pipeline, mock engine) | 209 checks pass |
| Roblox API usage | 91 files, 0 problems |
| Strict Luau type check | 91 scripts, 0 diagnostics |

An earlier report said the UI smoke test had 302 checks. That number included the place check.

## What the tests reach

698 of 797 functions under `src/` are called at least once (called, not necessarily checked).

| Code | Covered by |
|---|---|
| Rules, simulation, commands, serializer, content | Scenario tests (good) |
| Client controllers and all interface panels | UI smoke test only |
| `Bootstrap.server`, `ClientBootstrap`, `CampaignService`, `PersistenceService`, `RemoteService` | **Nothing** |
| Data tables | Loaded; partly validated |

## Mutation study

40 hand-picked bugs were injected into a copy, partly aimed at suspected holes, so this is not an
unbiased score. **29 passed every check**, including:

- Studio writing to the production save store, or the live game writing to the development one.
- Swapped remote handler arguments; the heartbeat never sending updates; updates sent to only the
  first player.
- Autosave disabled; the client never resyncing after a lost update.
- "Load" button sending a save (which overwrites the slot); "Call all levies" raising one army.
- A non-host allowed to pause; no income loss under occupation; administration cost dropped.
- Relations map colours inverted; tooltips never showing; compact panel width zero.

## What the mock engine cannot catch

Layout (overlap, clipping, text fit, scrolling), the phone layout, real input routing and layering,
deferred events and connection cleanup, network delay or failure, rendering of tweens, paths and
triangles, and the client-server code boundary (both share one module cache).

## Gaps, in order

1. Adapter boot test with fake Players, DataStoreService and remotes (in M1).
2. Save-safety cases P1-P7 (in M1).
3. Multiplayer test with two or three replicas: host change, rejoin mid-march, lost updates (before M4).
4. Occupation, permission and privacy tests before sieges.
5. Real saved files kept per format version; today the "version 1" save is made by stripping
   current output.
6. Long run beyond 20 years (a 200-year probe kept invariants, saves about 36 KB).
7. Performance budgets: tick time, message size, many armies.
8. CI that fails when any check is skipped.

## Tests each milestone needs

| Milestone | New tests |
|---|---|
| M1 save safety | One per case P1-P7, seen failing first; adapter boot test |
| M2 military integrity | Manpower conservation over years of raising; debt effects; disband from abroad and at sea; position during a march |
| M3 map truth | Geometry and adjacency agree; ownership change redraws colours and borders |
| M4 war | Multiplayer replica test; war state, contact, resolver determinism, casualties never exceed participants, save and load with a death |
| M5 living AI | Long all-AI runs with behaviour assertions (wars happen, houses react to threats) |

## Studio results recorded

| What was confirmed | By | Commit |
|---|---|---|
| Change house returns to the lobby and another house can be led | Director's recording | `7623343` |
| Map colours stay under the borders while zooming and dragging | Director | `d3e91c9` |
| M2: men and gold are finite (TEST_PLAN §3.11b) | Director | `f3c743f` |
| The map looks right (realms zoomed out, duchies zoomed in) | Director | `f5e1d95` |
| The painted land on the zoomed-in map looks right (TEST_PLAN §3.16) | Director | `2c35330` |

Not yet confirmed: M1 save safety against real DataStores, tile seams and frame rate, the painted
land on a phone, and the other procedures of [TEST_PLAN.md](TEST_PLAN.md) section 3.

## Studio checks for you

None of [TEST_PLAN.md](TEST_PLAN.md) section 3 has a recorded result. **Until M1 is done, treat any
save as disposable.** A short first pass (20 minutes) using the latest `main`:

1. Press F5, lead House Stark, open View then Output. Screenshot any red or orange lines.
2. TEST_PLAN §3.13 steps 2, 3 and 4 (whole map, zoom, atlas fade). Screenshot the whole map and a
   zoomed view of the Riverlands.
3. TEST_PLAN §3.11 steps 2 to 5 (raise, token, move, stop). Say whether the banner glides smoothly.
4. Resume at the fastest speed for one minute. Say whether it stutters, and screenshot Output.
5. On a phone or the Device emulator: say whether the text is readable.

## Running the checks

See the README. In this cloud container Selene 0.31.0 could not download its Roblox definitions
because it does not use the system certificate store; building the same version with the
`native-certs` feature fixes it. Your own computer is unlikely to need this.
