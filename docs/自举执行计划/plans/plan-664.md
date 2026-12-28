# Plan 664: Reconcile `TK-2..4` + Fix `BT-12` BVR Compiler & Codegen Bottlenecks

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, strictly disjoint `--owns`, NO `zig build` in subagents), `ZXC_RESIDENT_GENERATOR=0`, ZERO edits under `skills/blood-as-teacher/`.
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w659-stage3/bin/zxc-bootstrap` (`14,983,136 B` / `14.29 MiB`, `SHA-256 ece25a8c3a29086e4bf11527d91b583bf195be10473562ae86a5c26c70cf8a8f`)

## Phase 1: Parallel Implementation (3 Strictly Disjoint Tracks)

- [x] **Track 1 (`Iteration Reduction Vectorizer Author`, `--owns`: `packages/genz/src/analysis/iteration/reduction/`, `packages/genz/src/analysis/iteration/workflow/execute/emit_assembly.rx`, reduction tests in `packages/test/tests/`)**:
    - Pass `proven_bounds` from `emit_assembly.rx` into `reduction/lower.rx`.
    - Relax `reduction/condition.zx` & `reduction/operands.zx` to accept proven-in-bounds `u64` scalar limits (`while (s.i < lim)`) via `proven_bounds` (enabling `vec_sum_i64` & `bitset_and`).
    - Extend `reduction/body.zx`, `reduction/vector.zx`, and `reduction/emit.zx` for `.ones_count` (`PopCount`) reduction (with checked `Op.Add` overflow guard) and elementwise exclusive array write (`s.c[s.i] = a[s.i] <op> b[s.i]`) via structured `@/ast/emit` `@Vector` IR, plus `ReleaseFast`/`ReleaseSafe` equivalence & vector emission tests.
    - Cleanup: clean up 7-private-function lint hint in `ast_slices.zx` (`<= 6` private functions, zero lint errors/hints).
- [x] **Track 2 (`Bounds Interprocedural & Guard Proof Author`, `--owns`: `packages/genz/src/analysis/bounds/`, `packages/test/tests/bounds/bounds_elimination_test.zig`)**:
    - Propagate `preservesArgLen` and loop-preserved `StaticLength` through `entry_measure.zx` & `entry_facts.zx` (unblocking `nbody` `energy`/`advance`).
    - Add sound bounds & `witness.zx` replay support for guarded slice windows (`at + plen <= arr.length && plen > 0` for `wire_varint_codec`) and monotonically decreasing loop upper bounds (`s.end <= arr.length`, `s.end = s.end - 1`, `heapsort`).
    - Add `bounds_elimination_test.zig` cases and preserve `bounds_soundness_test.zig`.
    - Pre-commit cleanup (`behavior_health_diagnosis.md` 2026-12-27 21:03): consolidate the 9 small `bounds/` micro-fragments (`27–81L`) into cohesive modules (removing redundant micro-files), add prebuilt module-level CSR `CallerIndex` to eliminate per-function full-program rescans in `entry_facts.zx`, and trim `branch_bounds.zx` private functions to `<= 6`.
- [x] **Track 3 (`Ephemeral Scratch Rewind Author`, `--owns`: `packages/genz/src/analysis/uniqueness/order/placement/placement.zx`, `packages/genz/src/analysis/statements/emit/`, `bt17` ownership test in `packages/test/tests/`)**:
    - Route top-level `storageFree` pure call statements onto `zx_iteration_allocator` in `placement.zx` and emit immediate `zx_iteration_arena.rewindRetainingCapacity()` after emitting such statements in `statements/emit/`.
    - Pre-commit cleanup (`behavior_health_diagnosis.md` 2026-12-27 21:03): refactor `packages/genz/src/analysis/statements/emit/ephemeral_rewind.zx` to use `mut ctx` `@/ast/emit` builders instead of legacy by-value `@/ast/context` helpers.
    - Add `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` test coverage for statement-level `zx_iteration_arena` rewind.
    - **Scope Sync (Deferred to Plan 665)**: `analysis/entry/` single-call-site `inline fn` (for `nbody` `1.30x` & `wire_varint_codec` `1.07x`) and `BT-22` (`compress_gzip` decode) plus `[ ] DX-83` are deferred cleanly to **Plan 665** so Plan 664 lands as a verified milestone (`TK-2..4` reconciled, `7/9` `BT-12` BVR passing with `0` checksum mismatches; `[ ] BT-12` stays open until all BVR + subsystem targets pass).

## Phase 2: Pre-Commit Cleanups, Sequential Rebuild, Isolated `BT-12` Verification, Smoke & Closeout

- [x] Execute 2 disjoint cleanup subagents (`Bounds Consolidation & CallerIndex Author`, `Ephemeral Rewind Emit & Reduction Lint Author`) and kill both cleanly on completion; lifted `buildCallerIndex` into `collect_errors.rx` so `collectRow` keeps `zx_scratch_allocator` inside `parallelMap`.
- [x] Rebuild `packages/compiler` tests, `packages/cli` tests/`ReleaseFast`, and root `ReleaseFast` serially with pinned `w659-stage3` (`ZXC_RESIDENT_GENERATOR=0`).
- [x] Pass `test-simd-vectors`, `test-bounds-proof`, `test-ownership-contracts`, `test-bt17` (regular + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`), `test-mut`, `test-midend-opt`, plus `zxc lint --no-comments` and `zxc format --check`.
- [x] Confirm isolated `run_bench.py --group BT-12` achieves 0 failures / 0 checksum mismatches (`vec_sum_i64 0.99x`, `vec_index_write 1.00x`, `heapsort 0.93x`, `particles 0.71x`, `hashmap 0.97x`, `bitset_and 0.98x`, `str_to_u64 0.93x`, `wire_varint_codec 1.06x`; `nbody 1.29x` deferred to Plan 665); build `ReleaseSmall` `w664-stage1` (default 4 partitions, `16,686,144 B` / `15.91 MiB`; `-Dgenerated-partitions=0` hits 8 GB OOM guard) and pass 3x idle `smoke_stage1.py` (`10.39s/277MB`, `10.35s/277MB`, `10.35s/268MB`, `STAGE1_SMOKE=PASS`).
- [x] Re-check `docs/behavior_health_diagnosis.md`, reconcile `TK-2..4` & `TK-0..4` summary row as `[x]` in `docs/todos_self_hosted.md` (keeping `[ ] BT-12` open until `nbody` and `compress_gzip` decode pass), update `plan-664.md`, create `wave-664.md`, update `HANDOFF.md`, pass `audit_wave.py --wave-gate --unreferenced-bin .../w664-stage1/bin/zxc-bootstrap --check-serve`, `check_repo_rules.py`, `test_repo_rules.py`, `git diff --check`, remove `w664-stage1` & `/tmp/bt12_diag`, commit & push cleanly.
