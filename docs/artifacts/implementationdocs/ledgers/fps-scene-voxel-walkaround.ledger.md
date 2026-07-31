# Ledger — fps-scene-voxel-walkaround

Implementation document: `docs/artifacts/implementationdocs/fps-scene-voxel-walkaround.md`

## Piece: Stage 1 — World data model and deterministic terrain generation

Status: in progress
Started: 2026-07-30

Assigned files (per doc Stages / Repository touchpoints):
`sandbox/fps-scene/src/blocks.js`, `sandbox/fps-scene/src/world.js`,
`sandbox/fps-scene/test/world.test.js`.

### Progress notes

- 2026-07-30 — Read the implementation document in full. Scope guard: one
  coherent outcome (data model + generation + its test), explicit acceptance
  criteria, focused validation that stands alone. Proceeding.
- 2026-07-30 — Surveyed the tree: `sandbox/fps-scene/` contains only
  `vendor/PointerLockControls.js` and `vendor/three.module.js`. No `src/`, no
  `test/`, no package manifest anywhere in the repo. Stage 1 is greenfield.
- 2026-07-30 — Verified with a scratchpad probe that Node v22.22.3 module-syntax
  detection loads bare `.js` ESM under `node --test` with **no** `package.json`.
  This means no manifest has to be added (which would have been a design
  decision requiring escalation).

- confidence: initial — 90% — Contracts for `blocks.js`/`world.js` are given
  verbatim in the document, the stage is greenfield with no integration risk,
  and the ESM-under-`node --test` question (the one real unknown) was settled
  empirically before touching code.
<!-- zz-confidence:41fc71eb-e20c-4929-a72d-95763166b027:initial:90% -->

- 2026-07-30 — Wrote `src/blocks.js` (`BLOCK`, `MATERIALS`, `FACES`,
  `faceMaterial`) and `src/world.js` (`createWorld`, `createWorldFrom`,
  seeded value-noise height field, mulberry32 tree placement). Zero imports in
  `blocks.js`; `world.js` imports `./blocks.js` and nothing else.

- confidence: milestone-1 — 93% — Both modules written directly against the
  document's verbatim boundary contracts (index order, defaults, the
  `y < 0` bedrock rule, grass face divergence); the height/tree band arithmetic
  was checked by hand to satisfy `maxH + canopyHeight < sizeY` (9 + 4 = 13 < 16).
<!-- zz-confidence:41fc71eb-e20c-4929-a72d-95763166b027:milestone-1:93% -->

- 2026-07-30 — Wrote `test/world.test.js`: 23 tests over the block vocabulary,
  the `createWorldFrom` contract (index order, frozen object, mis-sized buffer,
  out-of-bounds air vs. `y < 0` bedrock), determinism per seed and divergence
  across seeds, column stratigraphy, the height band, neighbour continuity, and
  tree structure (rooted trunks, no orphan leaves, no ceiling clipping).
- 2026-07-30 — `node --test sandbox/fps-scene/test/world.test.js` → **pass**,
  23/23, 0 fail.
- 2026-07-30 — Corroborating check on the default world: block histogram
  `{air 36622, grass 4096, dirt 12288, stone 12138, wood 32, leaves 360}`, so 8
  trunks of 4 blocks; height histogram `{5:203, 6:1125, 7:1572, 8:1011, 9:185}`
  — the band is genuinely exercised end to end, not near-flat. `grep` confirms
  no `three`, `document`, `window` or `require(` in either source file.

### Files changed

- `sandbox/fps-scene/src/blocks.js` — new. Block ids, material bucket keys,
  face names, `faceMaterial`.
- `sandbox/fps-scene/src/world.js` — new. Read-only world contract plus seeded
  deterministic terrain and tree generation.
- `sandbox/fps-scene/test/world.test.js` — new. Stage 1 focused validation.

### Commands run

- `node --test <scratchpad probe>` — pass. Confirmed Node v22.22.3 loads bare
  `.js` ESM under `node --test` with no `package.json`, so no manifest was added.
- `node --test sandbox/fps-scene/test/world.test.js` — pass, 23/23.
- `grep -nE "three|document|window|require\(" src/world.js src/blocks.js` — no
  code hits (comment mentions only).

### Decisions and deviations

- Added `export const FACES = ['px','nx','py','ny','pz','nz']` to `blocks.js`.
  The document fixes that vocabulary for `faceMaterial` but never names it; the
  mesher needs it in stage 2 and the test iterates it. Additive only.
- `faceMaterial` returns `null` for `BLOCK.AIR` and unknown ids. The contract
  only specifies solid blocks; air is never meshed, and `null` fails loudly at a
  bucket lookup rather than silently inventing a key.
- Chose `seed = 1337` as the document's "fixed int" default; it names no value.
- Generation parameters: height band 5..9 (base 7, amplitude 2), 3-block dirt
  band, 4-block trunk, canopy slabs at +2..+4, corner-trimmed. Picked so that
  `maxH + canopyHeight = 13 < sizeY = 16` as the document requires.
- Shallow worlds (custom `sizeY` too small for the silhouette) skip trees rather
  than throwing or clipping them, and the height field clamps to `sizeY - 1`.
  The document specifies the band only for the default extents; skipping keeps
  hand-sized test worlds usable without a partial, floating tree.
- The world object is `Object.freeze`d. `data` is exposed because the contract
  requires it, so immutability after generation stays a convention there.

### Remaining work (later pieces — not done here)

- Stage 2: `src/mesher.js`, `test/mesher.test.js`.
- Stage 3: `index.html`, `src/render.js`, `src/physics.js`, `src/main.js`,
  `test/physics.test.js`.

### Blockers

None.

Status: completed.

- confidence: final — 93% — The focused validation ran and passed 23/23; every
  acceptance criterion is covered by an assertion, and the generated world was
  independently inspected (block and height histograms) to confirm the tests
  are exercising real variation rather than a degenerate flat world.
<!-- zz-confidence:41fc71eb-e20c-4929-a72d-95763166b027:final:93% -->

---

## Piece: Stage 2 — Pure culled-face mesher and its headless test

Status: in progress
Started: 2026-07-30

Assigned files: `sandbox/fps-scene/src/mesher.js`,
`sandbox/fps-scene/test/mesher.test.js`. Stage 3 files are explicitly out of
scope, and stage 1's files are not to be modified.

### Progress notes

- 2026-07-30 — Scope guard: one coherent outcome (one pure function plus its
  unit test), six explicit acceptance criteria, and a focused validation
  (`node --test sandbox/fps-scene/test/mesher.test.js`) that stands alone.
  Proceeding.
- 2026-07-30 — Read the implementation document, `src/blocks.js` and
  `src/world.js` in full. Confirmed the vocabulary I must consume:
  `FACES = ['px','nx','py','ny','pz','nz']`, `faceMaterial` returning `null` for
  air/unknown, and `getBlock` reporting stone for `y < 0` (implicit bedrock) and
  air for every other out-of-bounds coordinate.
- 2026-07-30 — Derived the six-face corner table by hand and verified each
  direction arithmetically on paper: for every face, `(v1-v0) x (v2-v0)` equals
  exactly the outward unit normal, so CCW-from-outside holds uniformly.

- confidence: initial — 90% — The mesher contract is given verbatim in the
  document, stage 1's exports are already in place and its tests pass, the one
  real correctness trap (winding) was resolved by hand-computing all six cross
  products before writing code, and the piece has no dependency on unwritten
  stage 3 files.
<!-- zz-confidence:e995b2b5-b4c2-46ca-bce2-b2b7c621921f:initial:90% -->

- 2026-07-30 — Wrote `src/mesher.js`: a private `FACE_GEOMETRY` table
  (neighbour offset, outward normal, four CCW-from-outside corners) keyed by the
  `FACES` names, a shared unit-square `UVS` table, and `buildMeshData(world)`.
  It allocates one scratch bucket per `MATERIALS` key, walks the world in
  `y, z, x` order, emits a quad per exposed face into that face's bucket with a
  **per-bucket** base (`bucket.positions.length / 3`), and converts to typed
  arrays at the end, skipping buckets with zero faces. A `faceMaterial` result
  that is not a known bucket key throws with the block id, face and coordinates
  rather than inventing a key. Only import: `./blocks.js`.

- confidence: milestone-1 — 92% — The mesher is a direct transcription of the
  document's boundary contract; the six-face table's winding was verified by
  hand before coding, the per-bucket base is read from the bucket's own vertex
  count so a global counter is structurally impossible, and `Uint32Array` is
  used for indices as invariant 5 requires.

<!-- zz-confidence:e995b2b5-b4c2-46ca-bce2-b2b7c621921f:milestone-1:92% -->

- 2026-07-30 — Wrote `test/mesher.test.js`: 22 tests over module hygiene
  (imports are exactly `['./blocks.js']`, no `require(`/`import(`/`document`/
  `window`/`THREE` in code), culling (isolated block = 6 quads covering all six
  normals; empty world = `{}`; two adjacent solids = 10 quads in all three axes,
  including across differing materials; a 3x3x3 solid = 45 not 162; border faces
  emitted but `y = 0` bottoms culled by bedrock; no duplicate or merged quads,
  every edge unit length), winding (cross product of **both** triangles dotted
  against the face normal, on a six-direction cluster and on the full seed-1234
  world, asserting all six directions were actually observed), buffer invariants
  (positions/3 = normals/3 = uvs/2, `indices.length === quads * 6`, every index
  `< vertexCount`, all UVs in `[0,1]`, integer in-range positions, unit
  axis-aligned normals constant per quad), bucketing (grass `py`→`grass_top`,
  sides→`grass_side`, `ny`→`dirt`; uniform blocks; keys drawn from and ordered
  by `MATERIALS`), and purity (byte-identical repeat output, world `data`
  unchanged, fresh buffers per call, unknown id throws).
- 2026-07-30 — `node --test sandbox/fps-scene/test/mesher.test.js` → **pass**,
  22/22, 0 fail.
- 2026-07-30 — Mutation probe, to prove the assertions bite rather than merely
  pass. (a) Reversed the `px` corner order: tests 9 and 10 (the two winding
  tests) fail, 20 pass — the winding assertion is load-bearing and no other test
  masks it. (b) Replaced the per-bucket base with a single global counter: six
  tests fail including "every bucket has its own index base starting at 0" and
  "every index is in range". Restored `src/mesher.js` from a scratchpad copy
  after each probe and confirmed it is byte-identical to the written version
  (`diff` → no output) before the final runs.
- 2026-07-30 — Regression check on stage 1: the full suite is 45/45 (23 world +
  22 mesher), so stage 1's contract has not drifted.
- 2026-07-30 — Note for the parent (not fixed here, the document is read-only):
  the document's verification plan step 4 says `node --test sandbox/fps-scene/test/`,
  but on this Node (v22.22.3) passing a **directory** to `--test` fails with
  `Cannot find module .../test` — it is treated as an entry file, not expanded.
  `node --test 'sandbox/fps-scene/test/*.test.js'` and `node --test` run from
  `sandbox/fps-scene/` both work and were used instead. This affects the
  document's stage-3 wording, not any stage-2 code.

### Files changed

- `sandbox/fps-scene/src/mesher.js` — new. `buildMeshData`, the six-face
  geometry table, per-material bucketing with per-bucket `Uint32Array` index
  bases.
- `sandbox/fps-scene/test/mesher.test.js` — new. Stage 2 focused validation,
  22 tests.

No stage 1 or stage 3 file was created or modified.

### Commands run

- `node --test sandbox/fps-scene/test/mesher.test.js` — pass, 22/22 (focused
  validation).
- `node --test sandbox/fps-scene/test/mesher.test.js` with reversed `px` winding
  — fail 2/22, exactly the two winding tests (intentional mutant, reverted).
- `node --test sandbox/fps-scene/test/mesher.test.js` with a global index
  counter — fail 6/22 (intentional mutant, reverted).
- `diff <scratchpad copy> sandbox/fps-scene/src/mesher.js` — identical after
  revert.
- `node --test 'sandbox/fps-scene/test/*.test.js'` — pass, 45/45.
- `node --test` from `sandbox/fps-scene/` — pass, 45/45.
- `node --test sandbox/fps-scene/test/` — **fails to launch** on Node v22.22.3
  (directory argument not expanded); see the note above.

### Decisions and deviations

- Traversal order is `y`, then `z`, then `x` — matching the world's storage
  index `(y * sizeZ + z) * sizeX + x`, so the walk is cache-linear. The document
  does not specify an order; any fixed order satisfies determinism.
- Buckets are pre-created for every `MATERIALS` key and dropped at the end if
  empty. This makes the returned key order always a subsequence of `MATERIALS`,
  independent of which block the traversal meets first — a stronger determinism
  guarantee than "same input, same buffers", and it is asserted.
- A `faceMaterial` result outside `MATERIALS` (including the `null` stage 1
  returns for air and unknown ids) throws an `Error` naming the block, face and
  coordinates. The document does not specify the behaviour; stage 1's ledger
  explicitly wanted it to "fail loudly at a bucket lookup", so a throw is the
  contract-consistent choice over silently skipping the face.
- `FACE_GEOMETRY` is module-private, not exported. The winding tests derive the
  triangle normals from the emitted `positions`/`normals` buffers instead, so
  they test the output rather than the table — a table exported for the test to
  read back would prove nothing.
- The quad triangulation is fixed as `(0,1,2)` + `(0,2,3)` and asserted, so
  stage 3 can rely on four consecutive vertices per quad.

### Remaining work (later pieces — not done here)

- Stage 3: `index.html`, `src/render.js`, `src/physics.js`, `src/main.js`,
  `test/physics.test.js`.
- Parent decision: the document's step-4 command wording versus this Node's
  directory-argument behaviour.

### Blockers

None.

Status: completed.

- confidence: final — 93% — The focused validation ran and passed 22/22 and the
  full suite is 45/45, so stage 1 has not drifted; every acceptance criterion
  maps to a specific assertion; and the two failure modes the document calls out
  as silent (winding, shared index base) were each proven detectable by
  deliberately introducing them and watching the suite fail, then reverting to a
  byte-identical file.
<!-- zz-confidence:e995b2b5-b4c2-46ca-bce2-b2b7c621921f:final:93% -->

---

## Piece: Stage 3 — Physics core + headless test, then browser wiring

Status: in progress
Started: 2026-07-30

Assigned files: `sandbox/fps-scene/src/physics.js`,
`sandbox/fps-scene/test/physics.test.js`, `sandbox/fps-scene/src/render.js`,
`sandbox/fps-scene/src/main.js`, `sandbox/fps-scene/index.html`. Stage 1 and
stage 2 files are explicitly not to be modified. `vendor/` is read-only.

Ordering directive from the parent: write and prove `physics.js` against its
test **first**; treat the browser files as thin glue over an already-trusted
core.

### Progress notes

- 2026-07-30 — Scope guard: one coherent outcome (a runnable scene), explicit
  acceptance criteria, and a focused validation
  (`node --test sandbox/fps-scene/test/physics.test.js`) that proves the only
  part provable headlessly. The browser trio is thin glue with two static,
  checkable criteria (import map specifier; no `moveForward`/`moveRight`).
  Proceeding rather than returning `needs-decomposition`.
- 2026-07-30 — Read the document in full, plus `src/blocks.js`, `src/world.js`,
  `src/mesher.js` and the stage 1/2 ledger sections. Confirmed the contracts I
  consume: `createWorldFrom(sizeX, sizeY, sizeZ, data)` with index
  `(y*sizeZ+z)*sizeX+x`, `isSolid` reporting stone for `y < 0` and air for every
  other out-of-bounds coordinate, and `buildMeshData` returning per-material
  `{positions, normals, uvs, indices}` with per-bucket index bases.
- 2026-07-30 — Inspected `vendor/`. `PointerLockControls.js` imports
  `Controls, Euler, Vector3` from the bare specifier `'three'`
  (`vendor/PointerLockControls.js:1-5`), which is exactly why the import map
  must map `"three"` and not only a subpath. **Finding for the parent:**
  `vendor/three.module.js:7` re-exports the bulk of the API
  `from './three.core.js'`, and `vendor/three.core.js` does not exist in the
  repository. The browser page therefore cannot load as-is. `vendor/` is
  read-only and fetching a file is outside my permitted scope, so this is an
  escalation, not something I fix here. It does not affect any of my assigned
  acceptance criteria, all of which are headless or static.
- 2026-07-30 — Float-epsilon plan for face snapping, before writing code: the
  downward-Y snap sets `y` directly to the integer block top, so "feet exactly
  at the floor top" is bit-exact. Every other snap derives the position from a
  face minus a half-extent (`blockMin - halfWidth`), and
  `(5 - 0.3) + 0.3 === 5.000000000000001` in IEEE754 — re-entering the block on
  the next test. Those four snaps therefore back off by `EPS = 1e-9`, which is
  ~7 orders of magnitude above the rounding error and ~6 below any assertion
  tolerance.

- confidence: initial — 88% — The `physics.js` contract is given verbatim in the
  document, the world contract it consumes is already proven by 45 passing
  tests, and the two named traps (touching-is-not-overlapping, and float
  re-entry after face snapping) were resolved on paper before writing code. Held
  below the stage 1/2 opener because three of the five files in this piece are
  browser glue I cannot execute, and I have already found a missing vendor file
  that blocks the visual half of the stage.
<!-- zz-confidence:f7127c7a-36d6-4760-abad-3a8c20371ba1:initial:88% -->

- 2026-07-30 — Wrote `src/physics.js`: `PLAYER`, `MOVE_SPEED`, `JUMP_SPEED`,
  `GRAVITY`, `MAX_DT`, `createPlayerState`, `aabbHitsSolid`, `stepPlayer`. Zero
  imports. `stepPlayer` clamps `dt` to `MAX_DT`, commands horizontal velocity
  outright from the input, honours `jump` only when `onGround`, splits the frame
  into substeps sized so no substep displaces the AABB by more than 0.5 block,
  and per substep applies gravity then resolves Y, X, Z in turn — each against
  the already-resolved position of the previous axes — snapping to the offending
  face and zeroing only that axis' velocity. `onGround` is recomputed from
  scratch each substep and set only by a downward Y resolution.
- 2026-07-30 — Wrote `test/physics.test.js`: 32 tests over module hygiene (zero
  imports, no `require(`/`import(`/`document`/`window`/`THREE`), the `PLAYER`
  and `createPlayerState` contracts, `aabbHitsSolid` (interior overlap, shared
  face on Y and X, bedrock below `y = 0`, horizontal out-of-bounds as air),
  purity (state and `world.data` unmutated, fresh nested objects returned),
  landing and rest (`y === 1` exactly, `velocity.y === 0`, `onGround`, then 100
  bit-identical zero-input frames), tunneling (`vy = -500` with `dt = 2.5`, plus
  a 4x4 sweep of extreme velocities and dts), `dt` clamping, walls (near face,
  far face, sliding on the free axis, an inside corner, 600 frames of pressing,
  a ceiling bump, and a sweep of every integer wall position from both sides),
  jumping (rise, `onGround` cleared, an airborne jump proven a no-op by
  comparing held vs released frames, 600 frames of held jump producing repeated
  landings and no climb, apex between 1 and 2 blocks), steps (cannot walk up a
  1-block step, can jump onto it and lands at `y === 2`), containment (all four
  edges clamped to `halfWidth`, sub-bedrock recovery to `y === 0`), and the
  input contract (commanded velocity, instant stop, missing/NaN input).
- 2026-07-30 — `node --test sandbox/fps-scene/test/physics.test.js` → **pass**,
  32/32.
- 2026-07-30 — Mutation probes, to prove the suite bites rather than merely
  passes. Each mutant was applied to `src/physics.js`, run, and reverted from a
  scratchpad copy; the final `diff` against that copy is empty:
  - `substeps = 1` (no substepping) → 2 fail, both tunneling tests.
  - `dt` clamp removed → 1 fail, the clamp test.
  - `EPSILON = 0` → 1 fail, the wall-position sweep. This one initially passed:
    the first draft's fixed walls happened to land on values that round
    correctly. Checking `(b + 0.3) - 0.3 < b` over `b = 0..64` showed only
    `b = 2` and `b = 32` round the wrong way, so the sweep test was added to
    cover every plane from both directions. The epsilon is now load-bearing.
  - `vy` not zeroed on ground contact → 5 fail (rest convergence, bit-stability,
    tunneling, ceiling, bedrock).
  - `jump` not gated on `onGround` → 2 fail (double jump, held-jump flying).
  - `Math.ceil(maxX) - 1` → `Math.floor(maxX)` (touching counts as overlapping)
    → 1 fail, the shared-face test.
  - a collision zeroing both horizontal axes → 2 fail (wall slide, inside
    corner).
  - west containment clamp disabled → 1 fail, the containment test.
- 2026-07-30 — `node --test 'sandbox/fps-scene/test/*.test.js'` → **pass**,
  77/77 (23 world + 22 mesher + 32 physics). Stages 1 and 2 have not drifted.

- confidence: milestone-1 — 90% — The physics core is done and every failure
  mode the document names as silent (tunneling, resting jitter, multi-jump,
  touching-as-overlap, feet-vs-floor) was proven detectable by deliberately
  introducing it and watching a specific test fail, then reverting to a
  byte-identical file. Not higher because the browser wiring is still unwritten
  and cannot be executed here.
<!-- zz-confidence:f7127c7a-36d6-4760-abad-3a8c20371ba1:milestone-1:90% -->

- 2026-07-30 — Wrote `src/render.js`: `MATERIAL_COLORS`, `createMaterials`
  (one `MeshLambertMaterial` per bucket key, flat asset-free colors, backface
  culling left ON so a winding regression stays visible), and
  `createWorldMeshes` (one `Mesh` per bucket; `position`/`normal`/`uv`
  `BufferAttribute`s plus the `Uint32Array` index, straight from the mesher's
  buffers). No logic: normals are uploaded as emitted rather than recomputed,
  because `computeVertexNormals` would paper over exactly the winding bug stage
  2 tests for. Throws if a bucket has no material.
- 2026-07-30 — Wrote `src/main.js`: world → mesh → scene assembly, ambient plus
  directional light, spawn on the surface of the centre column, pointer-lock
  overlay, keyboard input, resize handler, and the `requestAnimationFrame` loop.
  Invariant 6 is honoured and restated at the top of the file: the controls are
  used for `lock`/`unlock` and orientation only. The movement basis is derived
  from the camera yaw read out of `camera.quaternion` through an `Euler` in
  `YXZ` order — isolating yaw from pitch, so looking up or down does not shorten
  or reverse the stride — then flattened to XZ and normalized so a diagonal is
  not faster than a straight line. `stepPlayer` owns position; the camera is set
  to feet + `PLAYER.eyeHeight`. Jump is captured as an edge (`keydown` with
  `event.repeat` filtered) and consumed once per frame. `blur` and `unlock` both
  clear the held-key set, since a key released while unlocked never delivers its
  `keyup`. Resize updates both `camera.aspect` (with
  `updateProjectionMatrix`) and `renderer.setSize`.
- 2026-07-30 — Wrote `index.html`: import map mapping the bare specifier
  `"three"` to `./vendor/three.module.js` (plus a `"three/"` prefix entry),
  canvas, CSS crosshair, click-to-lock overlay, and the `type="module"` entry
  point.
- 2026-07-30 — Added three static wiring tests to `test/physics.test.js`, since
  the browser trio cannot be executed here but two of the acceptance criteria
  are mechanically decidable from source: the import map's `three` mapping is
  parsed out of the `<script type="importmap">` block as JSON and compared;
  `main.js` is checked, comments stripped, for `moveForward`/`moveRight` and for
  the presence of `stepPlayer(` and `PLAYER.eyeHeight`; and the three.js
  dependency is confined to `render.js`/`main.js` while `blocks`, `world`,
  `mesher` and `physics` stay free of it and of the DOM.
- 2026-07-30 — `node --check` on `src/physics.js`, `src/render.js` and
  `src/main.js` → all OK. Every relative import target in `main.js` and
  `render.js` was confirmed to exist on disk.
- 2026-07-30 — `node --test sandbox/fps-scene/test/physics.test.js` → **pass**,
  35/35. `node --test 'sandbox/fps-scene/test/*.test.js'` → **pass**, 80/80.
- 2026-07-30 — Noted but not touched: `git status` shows
  `.claude/hooks/zz-implementer-gate.sh` modified. That is not my change and I
  left it alone.

### Files changed

- `sandbox/fps-scene/src/physics.js` — new. `PLAYER`, `createPlayerState`,
  `stepPlayer`, `aabbHitsSolid`, plus the tuning constants. Zero imports.
- `sandbox/fps-scene/test/physics.test.js` — new. 35 tests: 32 on the physics
  core, 3 static ones on the browser wiring.
- `sandbox/fps-scene/src/render.js` — new. `createMaterials`,
  `createWorldMeshes`, `MATERIAL_COLORS`.
- `sandbox/fps-scene/src/main.js` — new. Scene assembly, input, controls, frame
  loop.
- `sandbox/fps-scene/index.html` — new. Import map, canvas, crosshair, overlay.

No stage 1 or stage 2 file was created or modified; `vendor/` was read only.

### Commands run

- `node --test sandbox/fps-scene/test/physics.test.js` — pass, 35/35 (focused
  validation).
- `node --test 'sandbox/fps-scene/test/*.test.js'` — pass, 80/80.
- Eight mutation probes against `src/physics.js` (listed above) — each produced
  a targeted failure; `diff` against the scratchpad copy after the last revert
  was empty.
- `node --check src/physics.js src/render.js src/main.js` — all OK.
- `git status --short`, `git diff --stat` — read-only inspection.

### Decisions and deviations

- Exported the tuning constants `MOVE_SPEED = 4.5`, `JUMP_SPEED = 9`,
  `GRAVITY = -28`, `MAX_DT = 0.1` from `physics.js`. The document fixes none of
  them. Exporting lets the test assert the jump arithmetic
  (`JUMP_SPEED^2 / (2|GRAVITY|) = 1.45` blocks — over one step, under two)
  instead of hard-coding magic numbers in two places. Additive only.
- Horizontal velocity is **commanded**, not accumulated: `vx = moveX * SPEED`
  every frame, in the air as on the ground. The document specifies no
  acceleration or friction model, and a walker that stops instantly needs no
  tuning constants that no test can pin.
- Face snapping backs off by `EPSILON = 1e-9` on all snaps **except** the
  downward-Y one, which assigns the integer block top directly so a resting
  player is bit-exact. See the float-rounding note above; the sweep test proves
  the epsilon is load-bearing.
- Sub-substep bedrock backstop (`if (y < 0) y = 0`) in addition to the world's
  `y < 0` solid rule. The Y resolution alone lifts a deeply-sunk player only one
  block per substep; the clamp recovers a state constructed below the plane in
  a single frame, which is what the acceptance criterion asks for.
- Containment zeroes the clamped axis' velocity, matching how a wall behaves.
  The document says only "clamped".
- `createMaterials` uses flat colors, no procedural textures. The document lists
  textures as optional and explicitly says they must not block the stage.
- The three static wiring tests live in `test/physics.test.js` rather than a new
  file, to stay inside the assigned file set.
- The simulation keeps running while the pointer is unlocked, with empty input,
  so a player who unlocks mid-fall settles onto the ground rather than freezing.

### Remaining work (later pieces — not done here)

- The visual checklist in the document's verification plan step 5 (eye height,
  gaze-relative WASD, clean collision, single jump, filled surfaces, shaded
  normals, rooted trees). I cannot open a browser; all of it is unverified by me.
- The document's own acceptance criterion "serving `sandbox/fps-scene/`
  statically yields a page with no console errors" cannot currently hold — see
  the blocker below. It is not one of this piece's assigned criteria.

### Blockers

None for the assigned criteria. One escalation for the parent:
`vendor/three.module.js:7` re-exports most of the three.js API
`from './three.core.js'`, and `vendor/three.core.js` is absent from the
repository (`vendor/` contains only `PointerLockControls.js` and
`three.module.js`). Every three.js symbol `render.js` and `main.js` import
exists in that vendored build — I checked each of `BufferAttribute`,
`BufferGeometry`, `Color`, `Group`, `Mesh`, `MeshLambertMaterial`, `Scene`,
`PerspectiveCamera`, `WebGLRenderer`, `AmbientLight`, `DirectionalLight`, `Fog`,
`Euler`, `Vector3` and `Controls` against the module's export lists — but the
page will fail to load until the missing file is vendored alongside it.
`vendor/` is read-only to me and fetching a file is outside my permitted scope,
so this is the parent's call.

Status: completed.

- confidence: final — 92% — The focused validation ran and passed 35/35 and the
  full suite is 80/80 with no stage 1/2 drift; every one of the eight assigned
  acceptance criteria maps to a specific assertion, and the six failure modes
  the document calls out as silent were each proven detectable by deliberately
  introducing them and watching a named test fail, then reverting to a
  byte-identical file. The reported figure for this run is the minimum
  checkpoint, 88%, held down by the browser trio being unexecutable here.
<!-- zz-confidence:f7127c7a-36d6-4760-abad-3a8c20371ba1:final:92% -->
