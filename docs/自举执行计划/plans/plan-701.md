# Plan 701 — `KIT-6A`: Cross-Arena Read-Only Query Scratch, `BitAnd` Bounds Proof, Cold Hints, `DX-106`, and `DX-111`

> First phase of `KIT-6` (`docs/todos_self_hosted.md`), strictly separate from `packages/kit/` feature additions (`AR-31`).
> Scope boundary: **zero** edits to `packages/website/` and `packages/kit/`.
> Parallelism: 3 strictly disjoint `--owns` tracks via `invoke_subagent` (`Model="Gemini Helium (XHigh)"`, `Workspace="inherit"`). Subagents MUST NOT run `zig build`, `zxc-bootstrap`, `blood`, or global `zxc format --write`.

## Shared Acceptance Criteria

- [x] `zxc` ReleaseFast rebuilt cleanly with pinned `stage0` (`w694-stage3/bin/zxc-bootstrap`).
- [x] All 7 kit test suites (14/14 tests) + relevant compiler/genz tests PASS.
- [x] `DX-111` repro (`return match <int_param>`) compiles cleanly with zero `unused local constant` error.
- [x] `DX-106` `smoke_stage1` passes `<= 12.0s` with zero regression (`11.94s`, `273MB`).
- [x] All **37/37** idle 4-way benchmark workloads produce bit-identical checksums (`failures=0`, `checksum_mismatches=0`) with verified `zx_iteration_arena` firing on spatial/text read-only queries (`interval_tree_stab` 0→7, `inverted_index_gallop` 5→9, `kd_tree_knn` 7→9, `bk_tree_hamming` 5, `vp_tree_metric` 7) and `BitAnd` bounds elimination in `deque_window.zig`.
- [x] `format:zray:check`, `format.mjs --check`, `git diff --check`, and `audit_wave.py --base HEAD --diagnosis-gate --check-serve` PASS (`PROD_ZIG=+0`, `SEED_NET=+0`).

## Track 6A-1 — Cross-Arena Query Scratch & `DX-111` (`--owns: packages/genz/src/analysis/uniqueness/order/placement/, packages/genz/src/analysis/uniqueness/order/placement_model.zx, packages/genz/src/analysis/functions/body/execute/driver/build_body_input.zx, packages/genz/src/printer/simplify/block_plan.zx`)

- [x] Add `"control"` to `FunctionReads` in `placement_model.zx` and pass it in `build_body_input.zx` (dropped `"symbols"` after discovering `lower.zig` passes `&.{}` for non-entry functions; derived symbol count/types directly from IR in `placement/sym_meta.zx`).
- [x] Generalize `placement/scalar_call_safe.zx` beyond `scalar_string` returns and blanket `Push`/`Sort`/`ListUpdate`/`Transform` bans using bounded BFS (depth `<= 6`, visited `<= 32`), idempotent `Scope`/IR binding collection (`placement/param_bindings.zx`), flat POD `value_free.zx`, and fixed-point parameter-taint tracking (max 12 passes) over callee `control`/`expressions`.
- [x] Fix `DX-111` in `packages/genz/src/printer/simplify/block_plan.zx` to omit unreferenced pure `constant_temp_operand` bindings even when `in.facts.uses.is_empty` is true.

## Track 6A-2 — `mut` Index Cold Hints & `BitAnd` Mask Bounds Proof (`--owns: packages/genz/src/analysis/tasks/parallel/execute/mutation/index_address.zx, packages/genz/src/analysis/bounds/check_modulo.zx, packages/genz/src/analysis/bounds/witness_const.zx`)

- [x] Emit `@branchHint(.cold)` in both `boundsFailure` and `reserve` (`cap == 0 and len > 0`) inside `index_address.zx` (keeping `checkBounds` `yes_count` accurate).
- [x] Extend `check_modulo.zx` and `verifyModulo` in `witness_const.zx` symmetrically to prove unsigned `BitAnd` masks against `arr.len - 1` and `len_var - 1` (`LengthEqVar` / `LessEqLen` / `UpperBound`).

## Track 6A-3 — `DX-106` Generic Scan Dedup (`--owns: packages/compiler/src/zx/analysis/analyzer/expressions/generics/, packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx, packages/compiler/src/rx/analysis/project/constraints/infer/flow/instantiate_call.zx, packages/compiler/src/zx/ir/canonical/expressions/rules/calls.zx`)

- [x] Create `generics/has_any_type_param.zx` exporting `hasAnyTypeParam(tables: Tables): bool` and export it from `generics/index.zx`.
- [x] Add optional `known_has_tp?: bool` to `count_params.zx` so `enter.zx` and `rx/.../instantiate_call.zx` scan `kind_type_param` once and skip the redundant scan inside `countParams`; switch `zx/ir/canonical/expressions/rules/calls.zx` to `bytes.indexOfScalar`.
- [x] Replace heap `seen: u32[]` linear `.includes` in `count_params.zx` and `has_type_param.zx` with stack `FixedArray<u32, 64>` + spill fallback.

## Integration & Verification (Main Controller)

- [x] Kill all 3 subagents, format & lint touched files.
- [x] Rebuild `zxc` ReleaseFast with pinned `stage0`.
- [x] Run 7 kit suites + targeted compiler/genz tests + `DX-111` repro + `smoke_stage1` (`DX-106`).
- [x] Run idle 37-workload 4-way benchmark + `--emit-zig` verification for `interval_tree_stab`, `inverted_index_gallop`, `deque_window`, `bk_tree_hamming`, `vp_tree_metric`, `kd_tree_knn`.
- [x] Update `todos_self_hosted.md` (`[x] DX-106`, `[x] DX-111`, log `DX-112`), write `waves/wave-701.md`, update `HANDOFF.md` to `KIT-6B`, audit, commit (ASCII-only), push `origin/master`.
