# Plan 716 — `KIT-6N`: `Arena` `8..32 KiB` Slab Recycling, Wide Dispatch `metricDist` Inlining & `Pop`-Preserving Direct `ListUpdate`

## Context & Goal

Following `d81477918` (`[x] DX-122` + `KIT-6M`, `smoke_stage1` `wall=12.04s`, `emit=7,971ms`, `max_rss=274MB`, `bin=15.85MB`, `bit_vector_rank_select` & `skip_list_ordered` `<= 1.06x` dual parity), side-by-side inspection of `kit-bench-715` generated Zig against `benchmarks/kit_4way/zig/` exposed three high-leverage first-principles `genz` root causes across the remaining `lat_over_1.06x=25` workloads:

1. **`4 KiB..32 KiB` Kernel `mmap`/`munmap` Dead Zone in `Arena.large_cache` (`arena_runtime/`)**:
    - `zray` binaries initialize `zx_exec_arena` over `init.arena.child_allocator` (`std.heap.page_allocator`). `Arena` routes `len <= 4,096` (`small_max_bytes`) to retained chunks and `len > 4,096` to `allocLarge`, but `large_cache_min_bytes` was set to `32,768` (`> 32 KiB`, caching only `64 KiB..8 MiB`).
    - Every `8 KiB`, `16 KiB`, and `32 KiB` nested scratch/iteration allocation (`self.pool != null`, e.g., `4,096`-element `u32[]` = `16 KiB` in `suffix_array_lcp`, `8..32 KiB` pool/CSR/tree buffers in `persistent_stack_share`, `graph_csr_algos`, `history_time_travel`, `persistent_vec_trie`, `interval_tree_stab`, `vp_tree_metric`, `linked_list_churn`, `ordered_set_rank`) missed `large_cache` and executed direct kernel `mmap()` + `munmap()` syscalls (~45–150 us overhead per iteration). Lowering the slab threshold to `> 4,096` specifically for nested arenas (`self.pool != null`) while keeping `> 32,768` for standalone root arenas (`self.pool == null`) and `cache_large = false` for `initExec` preserves both `BT-17` standalone `LargeNode` immediate free/remap and `KIT-6F` RSS bounds.
2. **`vp_tree/metricDist` Prematurely Rejected Before `loop_leaf_ok` (`entry/const.zx`, `entry/inlined.zx`)**:
    - After frontend inlining of `l2Dist` + `l1Dist` + `cosineDist`, `vp_tree/metric_dist.zx` (`6`-field `wide` record input, `Match` dispatch, `f64` scalar output) has ~200 expressions (`160 < expr_len <= 224`) and was rejected at `inlined.zx:80` (`> maximum_scalar_expressions = 160`) before reaching `loop_leaf_ok`, keeping ~500,000 calls out-of-line (`pub fn call`).
3. **`CollectionKind.Pop` Missing from `heap/leaf_list.zx` (`isHeapExpr`)**:
    - `listOpLeaf` in `packages/genz/src/analysis/heap/leaf_list.zx` did not propagate `previous: prev` for `CollectionKind.Pop`, causing swap-remove updates after `.pop()` (`const [next_slots, last] = s.active_slots.pop(); s.active_slots[idx] = last` in `linked_list_churn`) to miss `direct = true` and emit `if (cap != 0) ... else zx.duplicate(...)`.

## Hard Constraints

- `+0 B` inline size growth on `EmitState`, `LowerState`, `ProgramEnv`, `PlacementState`, and `SymbolTables` (`Arena` is a runtime stack struct, growing by 3 pointers = `+24 B`).
- `AR-31`: Zero edits to `packages/kit/`; zero edits to `packages/website/`; `PROD_ZIG <= 0`.
- Every modified `.zx` file `<= 275` lines, zero comments, `zxc format --check` and `zxc lint` clean.
- Subagents NEVER run `zig build`; all builds, tests, isolated 37-workload `kit_4way` runs, and `smoke_stage1.py` run serially in master.

## Disjoint Concurrent Tracks

- [x] **Track A — `Arena` `8..32 KiB` Nested `large_cache` Slab Recycling + `KIT-6N` Tracker Test** (`--owns`: `packages/genz/src/analysis/arena_runtime/const.zx`, `packages/genz/src/analysis/arena_runtime/declarations/model.zx`, `packages/genz/src/analysis/arena_runtime/declarations/prepare.zx`, `packages/genz/src/analysis/arena_runtime/declarations/methods/alloc/large_class.zx`, `packages/genz/src/analysis/arena_runtime/declarations/methods/large_node/large_range.zx`, `packages/test/tests/midend/cz1_compact_codegen_test.zig`)
    - Keep root `large_cache_min_bytes = 32768`, set `large_cache_classes = 11`, `large_cache_shift = 13`, and `base_slab = small_max_bytes * 2` (`8192`), allow `total > small_max` (`4096`) in `large_range.zx` when `self.pool != null` (preserving standalone root `BT-17` `8..32 KiB` immediate `rawFree`/`rawRemap`), wire `sym.large_shift` into `model.zx`, `prepare.zx`, and `inlined: true` `large_class.zx`, and add 20-iteration `16 KiB` slab-recycling regression test in `cz1_compact_codegen_test.zig`.
- [x] **Track B — Wide Record Switch-Dispatch `224`-Expression Scalar Loop-Leaf Inlining** (`--owns`: `packages/genz/src/analysis/entry/const.zx`, `packages/genz/src/analysis/entry/inlined.zx`)
    - Raise `maximum_loop_leaf_expressions` from `160` to `224` in `entry/const.zx` and allow `wide` scalar-returning inputs in `entry/inlined.zx` up to `maximum_loop_leaf_expressions` (`224`) when `loop_leaf_ok` holds (keeping non-loop `wide` scalar functions capped at `160`).
- [x] **Track C — `CollectionKind.Pop` Heap Provenance for Direct In-Place `ListUpdate` + Regression Test** (`--owns`: `packages/genz/src/analysis/heap/leaf_list.zx`, `packages/test/tests/ownership/mut_lowering_test.zig`)
    - Add `CollectionKind.Pop => { valid: false, allocated: false, previous: prev }` to `listOpLeaf` in `heap/leaf_list.zx` and add swap-remove direct-store regression test (zero `zx.duplicate`) in `mut_lowering_test.zig`.
- [x] **Master Integration — Fingerprint Bump, Serial Build, Tests, Isolated `kit_4way` & `smoke_stage1.py`** (`--owns`: `packages/compiler/src/backends/zig/fingerprint/const.zx`, `docs/`)
    - Bump Zig backend cache fingerprint (`v132 -> v134`), build `ReleaseFast` `zxc`, run all 11 test suites (`392/392` + `7/7`), measure isolated 37-workload `run_kit_bench.py` (`rss_over_1.50x=0`), and verify monolithic `ReleaseSmall` `smoke_stage1.py` (`12.06s / 274MB / 15.85MB PASS`).
