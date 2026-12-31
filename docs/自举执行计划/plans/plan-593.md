# Plan 593: Complete DX-40 (Zero-Alloc Constant Readonly Arrays & Pure RX/ZX Parallel SCC `BasisWorkflow`)

## Scope & Goal

Complete `DX-40` cleanly with `PROD_ZIG=+0/-0` (single-path `BasisWorkflow`, leaving `packages/genz/src/zx/uniqueness/basis.zig` untouched) using two strictly disjoint parallel subagent tracks (`Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`), then compile, audit generated Zig, benchmark, and verify serially from the main agent:

1. **`DX-40(1)` — Zero-alloc constant non-empty readonly array literals in `genz`**: Extend `static_list` (`model.zx`, `candidate.zx`, `lower.zx`), `sequence_run.rx` / `sequence_next.rx` / `sequence_run_model.zx` / `sequence_source.zx`, and all lockstep callers (`fresh_buffer.zx`, `callee_allocates.zx`, `placement_candidate.zx`) to promote readonly all-constant `u8[][]` (`["lit".bytes, ...]`) and scalar/enum/error `T?[]` (`[null, ...]`) array literals to `comptime` static slices without `allocator.dupe`, compact `keyword.zx` cleanly, and add a compiler/codegen regression test.
2. **`DX-40(2)` — Pure RX/ZX parallel SCC `BasisWorkflow` & hardened `collectCallees`**: Unify `packages/genz/src/analysis/uniqueness/flow/solve/` onto ONE single-source-of-truth SCC-layered parallel solver using ZX `.parallelMap(...)` (when `layer.length >= 16`, serial loop below) + hardened `scc_layers.zx` (bounds-checked `expr.lhs`/`expr.extra` & `callee < count` + `O(1)` epoch-stamp `seen` dedup) + pure ZX `visit_body.zx`, retire all dead single-threaded `fixpoint/` and unused `flow/body/*.rx` files (`unref == 0`), and keep `basis.zig` untouched (`PROD_ZIG=+0/-0`).

## Concurrent Disjoint Tracks (`invoke_subagent`, `Gemini Hydrogen (High)`, `Workspace="inherit"`)

- [x] **Track 593A (`--owns`: `packages/genz/src/analysis/static_list/{model,candidate,lower}.zx`, `packages/genz/src/analysis/expressions/aggregate/execute/{sequence_run.rx,sequence_run_model.zx,sequence_source.zx,sequence_next.rx}`, `packages/genz/src/analysis/collections/update/fresh_buffer.zx`, `packages/genz/src/analysis/uniqueness/order/{callee_allocates,placement_candidate}.zx`, `packages/genz/src/printer/text/identifier/keyword.zx`, and static-list regression test under `packages/test/`)**:
    - Extend `static_list/model.zx` (`Candidate` + `lhs`/`rhs`) & `static_list/candidate.zx` to accept `Kind.Optional` (inner `Scalar`/`Enumeration`/`ErrorSet`, items `None` / literal / `Some(literal)`) and `Kind.List(u8)` (items `Unary(StringBytes, String)`).
    - Update `sequence_source.zx`, `sequence_run_model.zx`, `sequence_run.rx`, `sequence_next.rx`, `next_child.zx`, `static_list_mode.zx`, and `static_list/lower.zx` (checking `inlineStored` so `state_active && inlineStored` `u8[][]` still avoids non-comptime `fromSlice(@constCast(...))`, while readonly/non-stored `u8[][]` lowers element `"lit".bytes` via inner `String` directly as `@as([]const u8, "...")`).
    - Update all lockstep `staticCandidate` callers (`fresh_buffer.zx`, `callee_allocates.zx`, `placement_candidate.zx`) and `Evaluation` literal builders (`sequence_operand.zx`, `record_list_operand.zx`, `value_tuple.zx`).
    - Evaluated `keyword.zx`: all branches already use `in[0]` + `in.length` fast dispatch against imported `const` strings with zero `.dupe` calls, so `keyword.zx` is kept zero-alloc without regression.
    - Added `packages/test/tests/ownership/dx40_static_list_test.zig` (`dx40-static-list-tests` in `test-zc-zero-copy` / `test-ownership-contracts`) asserting runtime correctness + `FailingAllocator(.fail_index = 0)` zero-alloc + `comptime` static slice emission with ZERO `allocator.dupe` for readonly `u8[][]`, `u32?[]`, and `string?[]` (and safe COW `.push` cloning on mutation).
- [x] **Track 593B (`--owns`: `packages/genz/src/analysis/uniqueness/flow/solve/`, `packages/genz/src/analysis/uniqueness/flow/fixpoint/`, `packages/genz/src/analysis/uniqueness/flow/body/{visit,analyze,select,build,prepare,text}.rx`, `packages/genz/src/analysis/uniqueness/flow/body/index.zx`, `packages/genz/src/analysis/uniqueness/order/index.zx`, `packages/genz/src/analysis/uniqueness/flow/memo/adopt.rx`; `basis.zig` untouched)**:
    - Implemented `flow/solve/scc_layers.zx` with bounds checks (`first < expr.extra.length`, `callee < count`) and `O(1)` epoch-stamp `seen: u32[]` dedup + `topology/layers` narrowing & non-empty layer compaction.
    - Implemented pure ZX `flow/solve/visit_body.zx` + `flow/solve/run_layer.zx` (`parallelMap` for `indices.length >= 16`, serial `loop` for `< 16`).
    - Unified `model.zx`, `run.rx`, `open_layers.zx`, `solve_layers.rx`, `apply_layer.zx` (plus cyclic `in_scc` convergence loop and allocation-exact `appendU32s`/`appendMemoWrites`) into ONE single-source-of-truth engine, and `git rm`ed all 30 dead single-threaded `solve/*`, `fixpoint/*`, `body/*.rx`, and `memo/adopt.rx` files (`unref == 0`).

## Verification Checklist

- [x] `packages/compiler` `zig build test` + `bootstrap-stage -Doptimize=ReleaseSmall` PASS (47s, `-Dstage0=...`)
- [x] Generated Zig audit on 17,813 files confirms constant `u8[][]`/`T?[]` `.dupe(&[_]...)` allocations eliminated (`632 -> 0`, `comptime_slices = 17,728`) and `keyword.zx` contains ZERO `allocator.dupe`
- [x] 3× isolated `scripts/smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap` PASS (`wall=11.26s/11.23s/11.26s`, median `11.26s <= 11.40s`, `max_rss=460/463/458MB << 1200MB`, `bin=14.38MB`, `STAGE1_SMOKE=PASS`)
- [x] `packages/cli` `zig build` + `zig build test` PASS (44s)
- [x] `packages/test` `test-ownership-contracts` (incl. `dx40-static-list-tests`), `test-function-updates -j2`, and `test-m2b` PASS
- [x] `npm run format:check`, `npm run test:rules` (56/56), `zxc lint packages/genz/src` (`LINT_RC=0`), `check_repo_rules.py --base HEAD --check-serve`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve` (`PROD_ZIG=+0/-0`, `AUDIT=PASS PLAN=OK`) PASS
