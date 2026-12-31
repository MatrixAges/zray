# Plan 598: `BT-17` Unified Escape Tiering, Graded Slab/Freelist Reclaimer & Deterministic Drop

## Goal

Implement the core three-tier memory model for `BT-17` (`docs/todos_self_hosted.md`) in `packages/genz` with zero GC, zero new syntax, zero `RawCode`/templates, and zero regressions on `m5_arena_test.zig` or `smoke_stage1.py` (`<= 12.0s / <= 1200 MB`):

1. **Tier 1 + Tier 2 Unified Graded Reclaimer (`zx.Arena` + reclaiming `execute` entry)**: Upgrade `zx.Arena` with 8 power-of-two small-block freelists (`32B..4096B` inside `<= 16 KiB` chunks) and doubly-linked `LargeNode` tracking for `> 4096B` / `align > 64` blocks with immediate `child.rawFree` + `child.rawRemap`, while preserving `inline_buf: [1024]u8`, `reset(65536)`, `rewindRetainingCapacity()`, `BT-4` debug hooks, and `CountingAllocator`/`FailingAllocator` contracts; route `pub fn execute(arena: *std.heap.ArenaAllocator, ...)` through `zx.Arena.init(arena.child_allocator)` + `defer zx_exec_arena.deinit()` when `Output` is `storageFree` so `rawFree` reclaims memory instead of leaking in monotonic `init.arena`.
2. **Region-Tree Escape Tiering & Complete Scratch Candidates**: Replace single-region boolean `escapes` with region-tree `live_region` propagation in `uniqueness/order/` so inner-loop values dead at an enclosing outer loop (`map_insert_u64`, `vec_sort_u64`) and outer-loop values read in nested inner loops (`str_join`) bind to the outer loop's `zx_iteration_arena` with `O(1)` rewind; add `MapSet`/`MapDelete`/`SetAdd`/`SetDelete`, `UnaryOperator.ArrayWithCapacity`, and `BinaryOperator.ArrayFilled` to scratch placement and wire `resultOwner(in.scratch)` + `recordScratchSite`.
3. **Deterministic Drop & Exclusive Buffer Reclamation**: Free old `entries` & 64B-aligned `slots+ctrl` in `Map.setSlow` (with `errdefer` on `new_entries`); add comptime generic `zx.drop(T, allocator, val)` in `growth/declarations/`; add proven-safe deterministic overwrite Drop on fresh exclusive `ListUpdate` (`alloc_churn_mixed`, `forest_lru_64x64`), exclusive `Map.set` with discarded `.previous` (`val_cap` on slice-valued `Map` entries -> `nested_map_vec_mut`), and exclusive plain-data loop-state reset `s.buf = []` capacity reuse (`len = 0` -> `str_push`).

## Step 1: Parallel Implementation (`Workspace="inherit"`, `Model="Gemini Hydrogen (High)"`)

### Track 1 (`OWNS: packages/genz/src/analysis/arena_runtime/**, packages/genz/src/analysis/entry/public/arena/**, packages/genz/src/analysis/module/workflow/execute/public_after_base.rx, packages/genz/src/analysis/types/definitions/{arena.rx, build.rx, arena_origin.zx, bundle_model.zx}`)

- [x] Upgrade `zx.Arena` with 8 power-of-two small-block freelists (`32B..4096B`) and doubly-linked `LargeNode` tracking for `> 4096B` / `align > 64` blocks (`rawFree` / `rawRemap` immediately to `child`), keeping `inline_buf: [1024]u8`, `reset(65536)`, `rewindRetainingCapacity()`, `BT-4` debug hooks, and `m5_arena_test.zig` invariants intact.
- [x] Wire `reclaim_entry` into `pub fn execute` when `Output` is `storageFree` using a local `zx.Arena.init(arena.child_allocator)` + `defer deinit()`.

### Track 2 (`OWNS: packages/genz/src/analysis/uniqueness/order/**, packages/genz/src/analysis/expressions/evaluate/{operator.zx, unary_result.zx, allocate_array.zx, binary/model.zx, binary/resolved.rx}, packages/genz/src/analysis/expressions/driver/**`)

- [x] Upgrade `placement_retained.zx` / `placement_observes.zx` / `placement_scopes.zx` / `placement_candidate.zx` / `placement_prefilter.zx` / `placement.zx` from boolean single-region escape to region-tree `live_region` propagation (`lca`, `isWithin`, concurrent-path guard, `Capture => Use.Borrow`, `field_only` parent escape guard, `Array.withCapacity` pre-sizing in `callee_drop_safe`/`callee_allocates` + `O(T)` `computeStorageFree`).
- [x] Add `MapSet`/`MapDelete`/`SetAdd`/`SetDelete`, `ArrayWithCapacity`, and `ArrayFilled` to scratch placement, enable safe top-level `zx_scratch_arena` for functions with loops or external calls, and wire `resultOwner(in.scratch)` + `recordScratchSite` into `allocate_array.zx` and `expressions/driver/`.

### Track 3 (`OWNS: packages/genz/src/analysis/growth/declarations/**, packages/genz/src/analysis/map_runtime/**, packages/genz/src/analysis/tasks/parallel/execute/map/**, packages/genz/src/analysis/collections/update/**, packages/genz/src/analysis/iteration/assignment/**`)

- [x] Implement `Map.setSlow` `errdefer allocator.free(new_entries)` and exclusive old `entries` + 64B-aligned `raw` buffer free on growth; add `val_cap` + `cow_clone`/`delete_cow` zeroing + `setOwned` for slice-valued `Map` entries; wire `resultOwner(in.scratch)` + `recordScratchSite` for mutating map ops.
- [x] Implement comptime generic `zx.drop(T, allocator, value)` in `growth/declarations/`.
- [x] Emit proven-safe deterministic overwrite Drop on fresh exclusive non-scalar `ListUpdate` (`collections/update/`), and `len = 0` capacity reuse on exclusive plain-data loop-state `s.buf = []` resets (`iteration/assignment/` + `scope/bindings/`), hardened with fail-closed budget exits (`drop_iter_check`, `drop_iter_derived`, `drop_iter_resolve`, `reset_alias`, `reset_taint`, `reuse_syms`, `owned_iteration_body`).

## Step 2: Serial Verification & Isolated Benchmarks (Main Agent Only)

- [x] Build `packages/compiler` (`ReleaseSmall` `bootstrap-stage` + `test`) and `packages/cli` (`install test`), plus single-batch `modules.zig` emission (`batch_size=6144`) and 10 single-caller micro-file cleanups.
- [x] Run core ownership/arena/collections/state/bounds suites (`test-bt16`, `test-map-set`, `test-m5-dx11`, `test-arena`, `test-ownership-contracts`, `test-zc-zero-copy`, `test-state-runtime`, `test-bounds-proof`) and add `bt17_memory_model_test.zig` (`5/5`, including escape soundness, `Destructure try`, and fail-closed deep-alias reset negative check).
- [x] Run isolated `run_bench.py --group BT-17` and `run_subsystems.py --group BT-17` + flagship sanity checks (`alloc_churn_mixed` `0.73x / 2.98 MiB`, `str_join` `1.01x / 2.08 MiB`, `str_push` `2.09 MiB`, `map_insert_u64` `2.19 MiB` `0.91x` RSS, `nested_map_vec_mut` `18.84 MiB`, `zoekt_trigram` `12/12` exact match & build RSS `210.64 MiB` `0.68x` Blood); `[ ] BT-17` kept unticked pending `TK-0..4` / `AR-32` / `BT-19..25` cross-BT convergence.
- [x] Run 3× isolated `smoke_stage1.py` (`11.72s / 11.91s / 11.73s`, `551 / 542 / 565 MB`, `15.47MB`, `STAGE1_SMOKE=PASS`), `format:check`, `test:rules`, `check_repo_rules.py`, `audit_wave.py --wave-gate`, commit & push cleanly.
