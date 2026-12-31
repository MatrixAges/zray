# Plan 712 — `KIT-6` First-Principles `genz` Nested-Loop Tuple Aliasing & Loop/Destructure Exclusivity Proving

## Context & Goal

Following `1d382c5f6` (`smoke_stage1` `wall=12.06s`, `emit=8,013ms`, `max_rss=273MB`, `37/37` `kit_4way` `rss_over_1.50x=0`), isolated inspection of the generated Zig for the top remaining `> 1.06x` `kit_4way` workloads (`suffix_array_lcp` `2.06x`, `vp_tree_metric` `1.95x`, `persistent_stack_share` `2.18x`, `segment_tree_lazy` `1.62x`, `deque_window` `1.53x`, `history_time_travel` `2.00x`) identified two cross-cutting first-principles `packages/genz` codegen bottlenecks:

1. **Nested-Loop & Post-Inline Capture Tuple Unpacking (`packages/genz/src/analysis/scope/bindings/`)**:
    - `alias_borrowed.zx` pre-filters `TupleField` candidates on `has_borrow`, skipping scopes where non-borrowed `TupleField` captures appear (such as inlined `l2Dist` / `cosineDist` in `vp_tree_metric`).
    - `alias_candidate.zx` rejects `TupleField` aliasing when `sym_in_state == src_in_state == true` without `has_borrow`, does not unwrap empty `Scope` wrappers around `TupleField` bases/initializers/elements, and rejects inner-loop read-only captures of outer loop state variables (`mutable_symbols[src_idx] == true`, causing 160–216 B outer state struct copies on every inner loop iteration in `suffix_array_lcp`, `vp_tree_metric`, and `persistent_stack_share`).
2. **Loop-Captured `mut` Arguments, Non-Empty `Scope` / Multi-Slot Object Destructuring, and `Iteration` Exclusive RHS (`packages/genz/src/analysis/tasks/parallel/execute/mutation/`)**:
    - `hoistable_cow.zx` and `exclusive_mut_param.zx` do not peel loop-capture `TupleField(Reference(cap_sym), slot)` back to outer `mut` parameters (`segment_tree/{push_range,range_add}`, `persistent_vec` loops).
    - `exclusive_mut_birth_step.zx` and `hoistable_cow_call.zx` (`peelValue` / `lookupBinding`) stop at non-empty `Kind.Scope` nodes (every `loop` with a `return:` clause) and only resolve destructuring slot `0` without projecting object destructuring fields (`segment_tree/from_values.zx` emitting 17 redundant `zx.reserveExclusive` guards across `applySet`/`applyAdd`/`pullNode`/`pushNode`).
    - `hoistable_cow.zx` (`isExclusiveRhs`) does not prove exclusivity of `Field*(Iteration)` / `Iteration` RHS on `MutWrite` (`deque/ensure_capacity.zx`, causing `zx.reserveExclusive` on every `pushBack`/`pushFront`/`popBack`/`popFront`).

## Hard Constraints

- `+0 B` inline size growth on `EmitState`, `LowerState`, `ProgramEnv`, `PlacementState`, and `SymbolTables`.
- `AR-31`: Zero edits to `packages/kit/`; zero edits to `packages/website/`; `PROD_ZIG <= 0`.
- Every `.zx` file `<= 360` lines, zero comments, `zxc format --check` and `zxc lint` clean.
- Subagents NEVER run `zig build`; all builds, regression tests, isolated 37-workload `kit_4way` benchmarks, and `smoke_stage1.py` run serially in master.

## Disjoint Concurrent Tracks

- [x] **Track A — Scope Capture Tuple Aliasing & Outer Loop State Read-Only Borrowing** (`--owns`: `packages/genz/src/analysis/scope/bindings/`)
    - Relax `alias_borrowed.zx` pre-scan to allow non-borrowed `TupleField` scopes into `alias_candidate.zx`.
    - Add `alias_tuple_source.zx`, `alias_tuple_reach.zx`, and `alias_tuple_escape.zx` to unwrap `Scope`-wrapped `TupleField` capture sources and prove inner-scope read-only scalar consumption + non-mutation of outer `mutable_symbols` (`src != source.in_place_state`, no reachable `Iteration`/`MutRef`/`MutWrite`/`MutProject` mutating `src`, and all reachable views of `sym` consumed solely by scalar projections/indexing/length queries).
    - Allow `sym_in_state == src_in_state` in `alias_candidate.zx` for immutable `TupleField` bindings.
- [x] **Track B — Loop-Capture `mut` Peeling, Multi-Slot Object Destructuring & `Iteration` Exclusive RHS** (`--owns`: `packages/genz/src/analysis/tasks/parallel/execute/mutation/`)
    - Add `ir_peel.zx` and `hoistable_cow_rhs.zx` in `mutation/` to peel non-empty `Kind.Scope` result expressions, resolve loop-capture `TupleField(Reference(cap), slot)` chains (`peelFieldChain`), share `isPreservingListOp` / `objField` / `SingleSpread`, and prove `Field*(Iteration)` / `Conditional` RHS exclusivity.
    - Wire `peelFieldChain` into `hoistable_cow.zx` (`matchPrefix`) and `exclusive_mut_param.zx` (`checkCallOrigin`), queue `Iteration` RHS checks in `hoistable_cow.zx`'s worklist, and extend `hoistable_cow_call.zx` (`lookupBinding`, `peelValue`) + `exclusive_mut_birth_step.zx` (`stepFrame`) for non-empty `Kind.Scope` and multi-slot tuple/object destructuring.
- [x] **Track C — True-Leaf Non-Allocating `mut` Helper `inline fn`, Fingerprint Bump & Serial Verification** (`--owns`: `packages/genz/src/analysis/entry/inlined.zx`, `packages/compiler/src/backends/zig/fingerprint/const.zx`, master serial)
    - Enable `inlined` in `entry/inlined.zx` for small (`<= 64` expressions), call-free, loop-free, non-allocating `MutRef`/`MutWrite` leaf functions (`applyAdd`, `applySet`, `pullNode`, `popBack`, `popFront`, etc.).
    - Bump Zig backend cache fingerprint (`v126 -> v127`), build `ReleaseFast` `zxc`, run `test-cz1 test-mut test-bt17 test-ownership-contracts` + `test-kit-*`, measure isolated `run_kit_bench.py` (`37/37` `rss_over_1.50x=0`, `checksum_mismatches=0`), and verify `ReleaseSmall` monolithic `smoke_stage1.py`.
