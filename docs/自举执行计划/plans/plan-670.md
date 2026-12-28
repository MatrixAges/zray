# Plan 670 — `[ ] DX-85`: `cap_rewrite.zig` Pure RX/ZX Lowering, `core` SSOT Consolidation & `smoke_stage1.py` Profile-Grouped RSS Curves

> Reference: `docs/todos_self_hosted.md` (`DX-85`) & `docs/behavior_health_diagnosis.md` (`2026-12-28 07:03`).
> Pinned `stage0`: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w668-stage3/bin/zxc-bootstrap` (`15,196,560 B` / `14.49 MiB`, `SHA-256 4e6a36a5abdb53f43a3d4b858dfee0db31d8350b82ae5943bf3d86075ff5cd9f`).

## Batch 1 — Core SSOT, Sentinel Cleanup & Smoke Profile Grouping (3 Disjoint Tracks)

- [x] **Track 1 (`Core SSOT & IR Helpers`)**:
    - `--owns`: `packages/core/src/store_table/{const.zx,is_effect_defer_handle.zx,slot_kind.zx,root.zig}`, `packages/core/src/expression_table/{segment_width.zx,constant_result.zx,remap.zx,index.zx}`, `packages/core/src/control_table/{remap_expressions.zx,index.zx,model.zig}`.
    - Unify `pctx_local_slot_mask`, `pctx_prefix`, `pctx_self_path`, `cap_handle_prefix`, `pctx_handle_prefix`, `pctx_defer_handle`, `effect_defer_handle_prefix`, `effect_defer_listener_handle`, `isEffectDeferHandle` (ZX + Zig `StoreTable`, no `store_table/index.zx`), `expression_table` (`segmentWidth`, `constantResult`, `remap` using `mut`), and `control_table` (`remapExpressions`, `ControlTable.dupe`).
- [x] **Track 2 (`Genz & Compiler-ZX Sentinel SSOT`)**:
    - `--owns`: `packages/compiler/src/zx/ir/canonical/stores/call.zx`, `packages/compiler/src/zx/analysis/analyzer/{stores/authorize.zx,local/initial.zx,expressions/traversal/imported/enter/enter.zx}`, `packages/compiler/src/rx/analysis/{state_hooks/listener_plan/check_callee_stores.zx,context/plan_root_step.zx,project/mixed/callees/post.zx}`, `packages/genz/src/analysis/{functions/body/execute/{driver/prepare_step.zx,transaction_plan.zx},store/begin/collect.zx,store/adapter/{atomic_ref_slot,commit_apply,context,mapped_slots,patch,read_ref_slot,read_ref_slot_slots,read_slot,resolve_slot}.zx}`.
    - Replace all scattered `2147483648` (`0x8000_0000`), `"$pctx."`, `"$pctx.self"`, `"$__zx_cap_"`, `"__zx_eff_defer*"` literals with `core/store_table/const` & `core/store_table/is_effect_defer_handle`.
- [x] **Track 3 (`Smoke RSS Profile Grouping & Tests`)**:
    - `--owns`: `scripts/smoke_stage1.py`, `scripts/test_repo_rules.py`.
    - Group `load_rss_history` & `evaluate_rss_curve` by build profile (`release-small-mono`, `release-fast-mono`, `release-small-part`, `release-fast-part`, `default`) with unit tests distinguishing `ReleaseSmall` vs `ReleaseFast` waves (including `wave-665..668` formats without `zxc_fast` false matches).

## Batch 2 — `cap_rewrite.zig` Pure RX/ZX Migration (2 Disjoint Tracks After Batch 1)

- [x] **Track 4 (`RX Context Pure-ZX Lowering & Facade`)**:
    - `--owns`: `packages/compiler/src/rx/analysis/context/{cap_rewrite_model,expected_context_types,prepare_cap_decls,inline_const_pctx,build_cap_clones,clone_stores,build_pctx_bridge,plan_cap_clones,plan_cap_rewrite,lower_cap_bridges,emit_pctx_bridge,widen_cap_captures,index}.zx`, `run_cap_rewrite.rx`, `packages/compiler/src/rx/analysis/state_hooks/index.zx`, `packages/compiler/src/rx/analysis/facade/facade.rx`, `packages/compiler/src/rx/analysis/execution_facade/{dispatch_mixed.rx,mixed.zx,model.zx,response.zx}`.
    - Replace `RxBuildPctxBridge` with `RxExpectedCapContexts`; move `prepare_cap_decls` + topological `lower_cap_bridges`/`emit_pctx_bridge` into `run_cap_rewrite.rx`; replace inline tables with `core/expression_table.remap` & `core/control_table.remapExpressions`; remove `copy(...).push(...)` loops and eliminate dead defer clone mutation + 3rd-layer `__pctx_eff` clone.
- [x] **Track 5 (`Thin Zig Host Adapter Cleanup`)**:
    - `--owns`: `packages/compiler/src/rx/analysis/project/mixed/{cap_rewrite,effect_hooks,ahead,state_hooks,listeners}.zig`.
    - Reduce `cap_rewrite.zig` from `615L` to a ~`175–210L` thin host adapter; eliminate all scattered `pctx`/`defer` string literals across mixed `.zig` hosts via `zx.ir.StoreTable.*`.

## Verification, 3-Stage Fixed Point & Closeout Checklist (Serial Main Agent Execution)

- [x] Kill all Batch 1 & Batch 2 subagents immediately upon completion.
- [x] Confirm `grep` finds 0 scattered `2147483648`/`$pctx.`/`__zx_eff_defer`/`$__zx_cap_`/`$__zx_pctx_` literals in target directories.
- [x] Build & test serially under `w668-stage3`: `packages/compiler`, `packages/pkgs`, root `ReleaseFast`, `packages/cli`, `test-state`, `test-standard-bt9-test-tier`, `test-module-generation`, `test-rx-formatting`, `test-zx-import-order`, `test-bounds-proof`, `test-ownership-contracts`, `test-bt17`, `test-mut`, `doc_examples_drift_test.ts`, `test_repo_rules.py`.
- [x] Clean-cache 3-stage monolithic `ReleaseSmall -Dgenerated-partitions=0` bootstrap (`w670-stage1/2/3`, `--max-rss-mb 12288`) -> verify `w670-stage2 == w670-stage3` bit-exact fixed point, 3x isolated `smoke_stage1.py` (`rss_curve[release-small-mono]` only compares against same-tier waves), rebuild `ReleaseFast` `./zig-out/bin/zxc`, and verify `packages/compiler` + `test-state` under `w670-stage3`.
- [x] Check off `plan-670.md` & `[x] DX-85` in `docs/todos_self_hosted.md`, write concise `docs/自举执行计划/waves/wave-670.md`, update `HANDOFF.md` (`<= 35` lines) & `.cleanup-keep`, pass `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin .../w670-stage3/bin/zxc-bootstrap` + `check_repo_rules.py` + `test_repo_rules.py`, prune temp stages & stale caches, commit (`feat(compiler): ...`, zero `Wave`/`wave`), push cleanly (`UNPUSHED=0`), and hand back for next queue item.
