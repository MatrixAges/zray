# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 196 = `Stage 4B` / `S4-B1` Complete)
> **Baseline Commit**: pending Wave 196 push on `master` (parent: `d8d9e7ec7`, Wave 195)
> **Pinned Stage0 Generator**: `.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap` (`w192-stage2`, preserved alongside `stage2c-clean-stage2` and `wave146-stage2`)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md` progress:
    - **Stage 0, 1A, 1B, 1C, 2A, 2B, 2C, `100x` Cold/Warm Compile Architecture (`Phase A1/A2/B1/B2/C1/C2`), Stage 3A, 3B, 3C, Stage 4A, Stage 4B (`S4-B1` + `S4-B2`), Stage 4C, and `Stage 4D` (`S4-D1`/`D2`/`D3`)**: **`[x]` COMPLETE**.
    - **Final Remaining Item in `docs/todos_diagnosis.md`**:
        - **`Stage 4D` / `S4-D4` (end-game self-hosted source simplification + clean Stage0 refresh)**:
            1. Simplify compiler bootstrap `.zx`/`.rx` sources using newly landed `Map<K, V>` / `Set<K>`, flat `T[]`, zero-copy `slice`, and pure-value `std:*` modules — **after** switching/refreshing a clean 3-stage `stage0` bootstrap binary that understands `Map<K, V>` / `Set<K>` / `ir_version = 39`!
            2. Execute Tier 2 milestone clean-cache 3-stage self-compile (`stage1 == stage2 == stage3`), full regression matrix, and cold benchmarks, and refresh pinned `stage0` before marking `S4-D4` / `Stage 4D` `[x]` and transitioning to `docs/todos_self_hosted.md`.
    - Strict rule: **Do NOT start any Zig deletion from `docs/todos_self_hosted.md` until `S4-D4` is `[x]` and all of `docs/todos_diagnosis.md` is 100% complete.**

## 2. Wave 196 Summary (`Stage 4B` / `S4-B1` Complete)

- **Map Literal Syntax & Lint Layout (`packages/compiler`, `packages/core`, `packages/lint`)**:
    - Added `Symbol.Hash` (`#`) + zero-gap `#{}` / `#{ ... }` layout formatting, `ExprKind.Map` parsing (empty `#{}` & arbitrary key/value pairs with optional trailing comma), `ast.MapEntry` in `packages/core/src/ast.zig`, RX/lint/syntax AST traversal, and `traversal/map/` contextual + unhinted `(k0, v0)` inference with `hashable_key.zx` validation.
- **Map/Set Uniqueness Exclusivity, Runtime Safety Fixes & `--warn-loop-copy` (`packages/genz`)**:
    - Tracked `buffer_slot` for `Kind.Map` & `Kind.Set` across `genz/src/analysis/uniqueness/`, passing static `isExclusiveTarget` into `emitOperation` (`map_set`, `map_delete`, `set_add`, `set_delete`) and lowering non-empty `#{...}` via `emitMapLiteral`.
    - Fixed `emitDeleteFn` miss path to clear `out.cap = 0` when `!exclusive` (preventing aliasing corruption on subsequent exclusive writes), and synced `emitSetFn` `new_cap` to `(bcount * 3) / 4` to halve growth allocations.
    - Added `map_set`/`map_delete`/`set_add`/`set_delete` to `loop_copy.zig` (`warning[perf-loop-copy]` with alias witness).
- **Verification**:
    - `smoke_stage1.py` (`w196-stage1` final source rebuild): `wall=6.03s max_rss=235MB bin=12.00MB` (`STAGE1_SMOKE=PASS`).
    - `packages/test`: `test-map-set` **`9/9 tests passed`** (including 5,000-iter CountingAllocator `$O(N)` `< 512 KiB / < 64 allocs` proof for Map & Set + 0 warnings, delete-miss sentinel COW isolation, `#{...}` literals) and `test-loop-string-copy` **`4/4 tests passed`**.
    - `packages/compiler` (`test`: `380/380`, `test-rx`: `39/39`) and `packages/cli` (`build`: `69 steps`, `test`: `35/35`, `CLI_E2E_MAP=PASS`): all PASS.
    - Checked `[x]` on `S4-B1` & `Stage 4B` in `docs/todos_diagnosis.md`.

## 3. Next Wave Recommended Target (`Stage 4D` / `S4-D4`)

- Proceed to **`Stage 4D` / `S4-D4`** (two clean phases if needed: first refresh pinned `stage0` if compiler `.zx` adoption of `Map`/`Set`/`slice` requires a `Map`-capable `stage0`, then simplify high-leverage compiler modules with `Map<K, V>` / `Set<K>` / `slice` and finish Tier 2 clean-cache 3-stage `stage1 == stage2 == stage3` + regression + cold benchmark + final `stage0` refresh):
    - **Note**: Any `.zx` source in `packages/compiler` or `packages/genz` using `Map<K, V>`, `Set<K>`, `#{...}`, or `.slice()` must be compiled by a `stage0` that supports `ir_version = 39` and those constructs, so bootstrap/promote `stage0` BEFORE converting compiler `.zx` sources to use `Map<K, V>` / `Set<K>`!
