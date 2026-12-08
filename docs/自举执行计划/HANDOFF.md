# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 197 = `Stage 4D` / `S4-D4` Part 1)
> **Baseline Commit**: pending Wave 197 push on `master` (parent: `a26b68a9b`, Wave 196)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w197-stage2/bin/zxc-bootstrap` (`w197-stage2`, supports `ir_version=39`, `Map<K, V>`, `Set<K>`, `#{...}`, `.slice(start, end)`)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md` progress:
    - **Stage 0, 1A, 1B, 1C, 2A, 2B, 2C, `100x` Cold/Warm Compile Architecture (`Phase A1/A2/B1/B2/C1/C2`), Stage 3A, 3B, 3C, Stage 4A, Stage 4B (`S4-B1` + `S4-B2`), Stage 4C, and `Stage 4D` (`S4-D1`/`D2`/`D3`)**: **`[x]` COMPLETE**.
    - **Final Remaining Item in `docs/todos_diagnosis.md` (`Stage 4D` / `S4-D4`)**:
        - **Part 1 (Done in Wave 197)**: Added `"ZxMap"`/`"ZxSet"` to `root_scope.zx` `seeds`; dogfooded zero-copy `.slice(start, end)` in 9 `packages/compiler/src/zx/analysis/` files; fixed `genz` cross-module `Map`/`Set` inlining bug (`inline/expression/copy.zx` `ExpressionKind.Map => SequenceKind.Map`), state hashing (`state/material.zx`), and borrow width (`state/borrowing/eligible_input.zx`); promoted `.zig-cache/verification-tmp/w197-stage2/bin/zxc-bootstrap`; verified multi-module `Map`/`Set` in `test-map-set` Test 10 (`10/10`) + full Tier 1 (`compiler` `380 + 39`, `cli` `69 steps / 35 tests`).
        - **Part 2 (Next Wave — Tier 2 Final Milestone)**:
            1. Fix the `zxc fmt` comma-inside-`<...>` line-wrap quirk observed on `Map<K, V>` in `packages/lint/src/source/` so `Map<string, u64>` formats cleanly on one line when short.
            2. Dogfood `Map<K, V>` / `Set<K>` (compiled with promoted `w197-stage2`) across high-leverage compiler `.zx` parallel key/value array lookups (e.g., `regular_calls/`, `function_sources/updates/`, `inference/sequences/defaults/`, `inference/object_closure/layout/`).
            3. Run **Tier 2 clean-cache 3-stage milestone** (`stage1 == stage2 == stage3`, 5 manifests byte-identical, 3 cold `main` benchmarks, target regression matrix), refresh pinned `stage0`, and check `[x]` on `S4-D4` and `Stage 4D` in `docs/todos_diagnosis.md`.
    - Strict rule: **Do NOT start any Zig deletion from `docs/todos_self_hosted.md` until `S4-D4` is `[x]` and all of `docs/todos_diagnosis.md` is 100% complete.**

## 2. Wave 197 Summary (`Stage 4D` / `S4-D4` Part 1)

- **Compiler Root Scope & Zero-Copy Slice Dogfooding (`packages/compiler`)**:
    - Added `"ZxMap"` and `"ZxSet"` to `seeds` in `packages/compiler/src/backends/zig/output/type_shards/root_scope.zx`.
    - Replaced 9 in-bounds `.splice(..., [])[1]` sites in `packages/compiler/src/zx/analysis/` with `.slice(start, end)`.
- **Genz Cross-Module `Map`/`Set` Fix (`packages/genz`)**:
    - Fixed `packages/genz/src/analysis/inline/expression/copy.zx` mapping `ExpressionKind.Map => SequenceKind.Map` (previously fell through to `copyComposite -> copyObject`, corrupting inlined `Map`/`Set` literals/`empty()` into `Object` rows and causing `IndexOutOfBounds` -> `OutOfMemory` in `object_input.zx`).
    - Updated `packages/genz/src/analysis/state/material.zx` (`Kind.Set` hashing `first`, `Kind.Map` hashing `first` + `second` with `needed > keys.length` forward-ref guard) and `packages/genz/src/analysis/state/borrowing/eligible_input.zx` (`Kind.Map || Kind.Set => 6`).
- **Promoted Bootstrap & Verification**:
    - `w197-stage1` smoke: `wall=8.08s max_rss=226MB bin=12.00MB` (`STAGE1_SMOKE=PASS`).
    - `w197-stage2` smoke (promoted): `wall=6.01s max_rss=232MB bin=12.00MB` (`STAGE1_SMOKE=PASS`).
    - `packages/test` with `w197-stage2`: `test-map-set` **`10/10`** (including multi-module Test 10), `test-slice-views` **`3/3`**.
    - `packages/compiler` (`test`: `380/380`, `test-rx`: `39/39`) and `packages/cli` (`build`: `69 steps`, `test`: `35/35`, plus 4 CLI multi-module `Map`/`Set` bisect cases): all PASS.

## 3. Next Wave Target (`Stage 4D` / `S4-D4` Tier 2 Closing Wave)

- Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w197-stage2/bin/zxc-bootstrap"` (`w197-stage2`, preserved alongside `w192-stage2`).
- Fix `zxc fmt` comma handling inside `<...>` (`Map<K, V>`), dogfood `Map<K, V>`/`Set<K>` in compiler `.zx` modules, run Tier 2 clean-cache 3-stage self-compile (`stage1 == stage2 == stage3`) + cold benchmark + final `stage0` refresh, tick `S4-D4` & `Stage 4D` `[x]` in `docs/todos_diagnosis.md`, then transition cleanly into `docs/todos_self_hosted.md` on the following wave.
