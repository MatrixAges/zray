# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 194 = `Stage 4A` / `S4-A2b`)
> **Baseline Commit**: pending Wave 194 push on `master` (parent: `04e9be312`, Wave 193)
> **Pinned Stage0 Generator**: `.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap` (`w192-stage2`, preserved alongside `stage2c-clean-stage2` and `wave146-stage2`)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md` progress:
    - **Stage 0, 1A, 1B, 2A, 2B, 2C, `100x` Cold/Warm Compile Architecture (`Phase A1/A2/B1/B2/C1/C2`), Stage 3A, 3B, 3C, and Stage 4A (`S4-A1` + `S4-A2`)**: **`[x]` COMPLETE**.
    - **Remaining before self-hosting (`docs/todos_self_hosted.md`)**:
        1. **`Stage 4B` (`S4-B1`)**: Built-in `Map<K, V>` (ordered/hashed open-addressing + tombstones + `map.get/set/has/delete/keys/values/entries`) and `Set<K>` (`set.has/add/delete/union/intersect/diff` + exclusivity/COW/bounds/SMT array theory).
        2. **`Stage 4C` (`S4-D4`)**: Structured concurrency (`task.all(list)` / `task.race(list)` + nursery join-or-cancel).
    - Strict rule: **Do NOT start any Zig deletion from `docs/todos_self_hosted.md` until all remaining items in `docs/todos_diagnosis.md` (`S4-B1`, `S4-D4`) are `[x]`.**

## 2. Wave 194 Summary (`Stage 4A` / `S4-A2b`)

- **Loop exclusive string append fusion (`packages/genz/src/zx/string_append.zig`)**:
    - Identifies linear exclusive loop state update chains matching `` s.acc = `${s.acc}${piece}` `` (zero aliases/escapes across the chain) and lowers them to loop-hoisted `ZxSlice(u8)` + `zxReserveExclusive` + `@memcpy` amortized growth.
    - Emits structured `ZxSlice` & `zxReserveExclusive` declarations in `types.zig` when a module lacks `List(T)` types.
    - Verified at runtime with a counting allocator over 10,000 iterations (40,000B output, `< 512 KiB` total allocation, `< 64` alloc calls) plus non-empty `"start"` multi-piece int interpolation and safe non-fusion under aliasing (`const snap = s.acc`).
- **Static `--warn-loop-copy` diagnostics (`packages/genz/src/zx/loop_copy.zig`, `packages/cli`)**:
    - Analyzes `Uniqueness.Plan` across `program.body` and `program.functions` (`ControlBody` blocks) and emits `warning[perf-loop-copy]` with location and borrow/alias conflict witness for degraded collection updates and non-fused loop string appends.
    - Added `zxc check` command and `--warn-loop-copy` flag to `zxc check` and `zxc lint [--semantic]`, verified with CLI e2e checks and standalone `test-loop-string-copy` (`All 4 tests passed.`).
- **Verification**:
    - `smoke_stage1.py` (`w194-stage1`): `wall=6.05s max_rss=239MB bin=11.89MB` (`STAGE1_SMOKE=PASS`).
    - `packages/compiler` (`zig build test`, `zig build test-rx -Dgenerated-partitions=0`), `packages/cli` (`zig build`, `zig build test`, `CLI_E2E=PASS`), `packages/test` (`test-loop-string-copy` 4/4 pass), `audit_wave.py --diagnosis-gate`, and `check_repo_rules.py`: all PASS.

## 3. Next Wave Recommended Target (`S4-B1`: Built-in `Map<K, V>` & `Set<K>`)

- Per `docs/todos_diagnosis.md`, proceed directly to **`Stage 4B` (`S4-B1`)**:
    1. Carefully inspect how `List(T)` / `Slice` built-in generic collection types are represented across `packages/core/src/ir.zig`, `packages/compiler/src/zx/analysis/semantic/`, `packages/compiler/src/zx/analysis/analyzer/`, `packages/genz/src/analysis/` (`types`, `collections`, `uniqueness`, `growth`), and `packages/compiler/src/verification/` before designing `Map<K, V>` and `Set<K>`.
    2. Follow `WAY.md` and `AGENTS.md`: verify with a minimal pilot slice and `smoke_stage1.py` (`<=1200MB / <=12s / <=13MB`), keeping compiler self-compile performance intact and adding standalone real-executing tests under `packages/test/tests/collections/`.
