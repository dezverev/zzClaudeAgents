# FPS voxel walk-around scene

## Problem context

A disposable test fixture: a single-page three.js scene where a user pointer-locks
and walks around a small Minecraft-like world. It exists to exercise the `zz-*`
subagent workflow end to end against real work — it is **not** part of the
distribution this repository ships. Everything lives under `sandbox/fps-scene/`.

No block placing or breaking, no saving, no chunk streaming, no multiplayer.

## Approved design

**Selected solution: Culled-face meshing into per-material BufferGeometry**

Ground truth is a dense flat `Uint8Array` of block-type ids exposed read-only as
`getBlock(x,y,z)` / `isSolid(x,y,z)`. Rendering and collision both consume that
contract and never touch each other. The mesher emits a quad only where a solid
block faces air — plain per-face culling, **no greedy merging**. The mesher is a
pure function with no three.js import, which is what makes it headlessly
testable; the same is true of the physics core.

Rejected, do not reconsider: naive per-block meshes (misses 60fps), and
`InstancedMesh` per material (wastes interior geometry, far less unit-testable).

## Invariants

These hold across all three stages. Breaking one is a regression even if tests pass.

1. The world is exposed **only** as `getBlock`/`isSolid`, and is never mutated
   after generation.
2. `world.js`, `mesher.js`, and `physics.js` import no three.js and touch no DOM.
   `physics.js` imports nothing at all.
3. Out-of-bounds is air, **except** `y < 0`, which is solid — an implicit bedrock
   plane so a falling player is caught. Horizontal containment is owned by
   `physics.js`, not the world. Document this at the definition site.
4. Block `(x,y,z)` spans `[x,x+1] × [y,y+1] × [z,z+1]`, with `y` up. Player
   position means **feet** (AABB min-Y), never eyes.
5. Faces are emitted per block with no greedy merging, bucketed per material,
   with **per-bucket** index bases, in `Uint32Array` (a 64×64×16 world can exceed
   65535 vertices per bucket).
6. `PointerLockControls.moveForward` / `moveRight`
   (`sandbox/fps-scene/vendor/PointerLockControls.js:161,183`) are **never
   called** — they mutate `camera.position` directly and know nothing about
   collision, so movement would look correct on flat ground and silently pass
   through walls. The controls supply pointer lock and camera *orientation*
   only; `main.js` owns position through `stepPlayer`.
7. Tests import only `node:test` and `node:assert`. No test framework, no
   package manager, no build step, no network.
8. Nothing outside `sandbox/fps-scene/` is touched. `vendor/` is read-only.

## Repository touchpoints

```
sandbox/fps-scene/
  index.html            import map, canvas, crosshair, click-to-lock overlay
  vendor/               three.module.js, PointerLockControls.js  (READ-ONLY)
  src/blocks.js         BLOCK, MATERIALS, faceMaterial            no imports
  src/world.js          createWorld, createWorldFrom              imports blocks
  src/mesher.js         buildMeshData                             imports blocks
  src/physics.js        PLAYER, createPlayerState, stepPlayer     imports nothing
  src/render.js         createMaterials, createWorldMeshes        imports three
  src/main.js           loop, input, controls, camera             imports all
  test/world.test.js
  test/mesher.test.js
  test/physics.test.js
```

Dependencies are strictly one-directional, in that order.

## Boundary contracts

Carry these signatures verbatim; they are what the stages agree on.

`src/blocks.js`
- `export const BLOCK = { AIR: 0, GRASS: 1, DIRT: 2, STONE: 3, WOOD: 4, LEAVES: 5 }`
- `export const MATERIALS = ['grass_top', 'grass_side', 'dirt', 'stone', 'wood', 'leaves']`
  — the material-bucket key set; the mesher may emit only these keys.
- `export function faceMaterial(blockId, faceName)` → material key string.
  `faceName` ∈ `'px'|'nx'|'py'|'ny'|'pz'|'nz'`. Grass is the only block needing
  per-face divergence: `py` → `grass_top`, `ny` → `dirt`, sides → `grass_side`.

`src/world.js`
- `export function createWorld(options)` → `world`, where
  `options = { sizeX = 64, sizeZ = 64, sizeY = 16, seed = <fixed int> }`.
- `world = { sizeX, sizeY, sizeZ, data /* Uint8Array, sizeX*sizeY*sizeZ */,
  getBlock(x,y,z), isSolid(x,y,z) }`
- Index order fixed: `(y * sizeZ + z) * sizeX + x`. Integer inputs are floored by
  the caller, not by the accessors.
- `export function createWorldFrom(sizeX, sizeY, sizeZ, data)` — thin constructor
  over a caller-supplied array, for hand-written test worlds.

`src/mesher.js`
- `export function buildMeshData(world)` →
  `{ [materialKey]: { positions: Float32Array, normals: Float32Array,
  uvs: Float32Array, indices: Uint32Array } }`. Keys with zero faces are omitted.
- Emits a quad for face `f` of `(x,y,z)` iff `isSolid(x,y,z)` and
  `!isSolid(x+dx, y+dy, z+dz)`. Four vertices per quad, six indices, CCW viewed
  from outside, unit-square UVs per quad.

`src/physics.js`
- `export const PLAYER = { halfWidth: 0.3, height: 1.8, eyeHeight: 1.62 }`
- `export function createPlayerState(x, y, z)` →
  `{ position: {x,y,z}, velocity: {x,y,z}, onGround: false }` — `position` is feet.
- `export function stepPlayer(state, input, world, dt)` → **new** state (does not
  mutate its argument). `input = { moveX, moveZ, jump }`, world-space and already
  normalized (or zero); `jump` is an edge.
- `export function aabbHitsSolid(world, minX, minY, minZ, maxX, maxY, maxZ)` → boolean.
- Internally: fixed substepping so no substep displaces the AABB by more than
  0.5 block; per-axis resolution Y, then X, then Z, snapping to the offending
  block face and zeroing that axis' velocity. `onGround` set only by a downward
  Y resolution.

`src/render.js`
- `export function createMaterials()` → `{ [materialKey]: THREE.Material }`
- `export function createWorldMeshes(meshData, materials)` → `THREE.Group`, one
  `Mesh` per material key.

## Stages

### Stage 1 — World data model and terrain generation
Files: `src/blocks.js`, `src/world.js`, `test/world.test.js`.
Deterministic seeded generation: stone base, dirt band, grass surface, gentle
height variation, a handful of trees (wood trunk, leaf canopy). Height band must
satisfy `maxH + canopyHeight < sizeY`.
Validation: `node --test sandbox/fps-scene/test/world.test.js`

### Stage 2 — Pure culled-face mesher
Files: `src/mesher.js`, `test/mesher.test.js`.
Validation: `node --test sandbox/fps-scene/test/mesher.test.js`

### Stage 3 — Browser app: rendering, controls, collision
Files: `index.html`, `src/render.js`, `src/physics.js`, `src/main.js`,
`test/physics.test.js`.
The import map **must** map the bare specifier `"three"` to
`"./vendor/three.module.js"` — `PointerLockControls.js` imports `'three'` at its
top, so a subpath-only map fails to load the controls.
`MeshLambertMaterial` with flat per-material colors plus an `AmbientLight` and a
`DirectionalLight` is sufficient and asset-free. Procedural textures are optional
and must not block the stage.
Validation: `node --test sandbox/fps-scene/test/physics.test.js`, then
`node --test 'sandbox/fps-scene/test/*.test.js'`

## Acceptance criteria

- `node --test 'sandbox/fps-scene/test/*.test.js'` passes using only `node:test`
  and `node:assert` — no browser, no GPU, no network, no installed packages.
  (A bare directory argument does **not** work on Node 22: `node --test <dir>`
  treats it as an entry file and fails with `Cannot find module`. Use the glob,
  or run `node --test` from inside `sandbox/fps-scene/`.)
- `world.js`, `mesher.js`, `physics.js` contain no `three` import and no DOM
  reference; `physics.js` imports nothing at all.
- `buildMeshData` emits a quad exactly where a solid block faces air and nowhere
  else; no two coplanar quads are merged.
- Serving `sandbox/fps-scene/` statically yields a page with no console errors.

## Risks

- **Winding.** Inconsistent winding across the six face directions shows up only
  as invisible faces under backface culling, and a test that merely counts
  vertices will not catch it. Assert the cross product's dot against the outward
  normal arithmetically.
- **Per-bucket index bases.** A single global index counter across material
  buckets is the classic bug when output is bucketed. Assert every bucket's
  indices start at 0.
- **Feet vs eyes.** Conflating the two by one `eyeHeight` makes the player sink
  or float; it reads as a physics tuning problem.
- **Tunneling.** A tab-restore producing a multi-second `dt` drops the player
  through the floor. Clamp `dt` and substep.
- **Resting jitter.** Re-applying gravity every frame without zeroing
  `velocity.y` on contact produces visible shaking at rest.
- **Multi-jump.** Reading `jump` as key-held rather than as an edge gated on
  `onGround` lets the player fly.
- **Touching is not overlapping.** If `aabbHitsSolid` counts a shared face as a
  hit, the player can never stand anywhere.

## Verification plan

1. `node --test sandbox/fps-scene/test/world.test.js` — after stage 1.
2. `node --test sandbox/fps-scene/test/mesher.test.js` — after stage 2, plus a
   re-run of (1) to prove no contract drift.
3. `node --test sandbox/fps-scene/test/physics.test.js` — after stage 3's physics
   core, before the browser wiring is trusted.
4. `node --test 'sandbox/fps-scene/test/*.test.js'` — full suite.
5. Static-serve and walk the on-screen checklist: load → look → move → collide →
   jump → visual inspection. Specifically: eye height reads ~1.6 blocks (horizon
   near mid-screen on flat ground); WASD is relative to gaze, not world axes;
   walking into a hillside stops cleanly with no shake or sink; Space jumps once
   and holding it does not fly; every visible surface is filled (a missing face
   means wrong winding); faces of different orientation differ in brightness
   (uniform shading means normals are wrong); trees are rooted, not floating.
