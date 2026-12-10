# Wave 256: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3u (Bypass `text_held` Request Wrapper Contention & Clear 12/25 Remaining Conflicts)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w256-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 18 modified `.zx`/`.rx` files, no `stage0` promotion)

## 1. Root Causes Fixed & Scope (18 Modified Files; Zero-Effect Attempts Cleanly Reverted)

In `packages/genz/src/analysis/uniqueness/sites/call_slot_contests.zx`, request-builder helpers that pack a `string[]` (or `string`-containing) field alongside mutable state into a request struct mark `text_held = true` for that slot, causing `call_slot_contests` to treat the wrapper call as contested even when the downstream consumer only read-only borrows the text slice. Inlining those text fields at the RX call site — alongside replacing `.omit(["builder"])` view spreads (`fromSlice(..., 0)`) and nesting `<Else>` branches inside early-return `<If>` blocks — eliminated **12** of the remaining **25** conflicts with zero extra copies added:

1. **`execution` `program/lower` + `store/initializer` Builder Chain (`7 -> 0`, 8 files)**:
    - Replaced both `...$in.omit(["builder"])` spreads in `packages/compiler/src/rx/analysis/program/lower/fulfill_call_body.rx` with explicit field lists (removing `list.bindings` `.view()` + `fromSlice(..., 0)` `shared_storage` x2).
    - Narrowed `packages/compiler/src/rx/analysis/program/lower/link_input.zx` to take scalar `base`/`base_extra`/`base_strings` instead of `builder`/`active`, returning `LinkingRequest.Omit("scope")`, and constructed `scope: { active, target_names: <builder>.sym_text.names, target_types: <builder>.sym_loc.types }` directly on `../linking/run` across `fulfill_call_body.rx`, `fulfill_call_tail.rx`, `fulfill_value.rx`, and `packages/compiler/src/rx/analysis/store/initializer/link_step.rx`.
    - Nested `<Else>` branches inside early-return `<If>` blocks across `fulfill.rx`, `fulfill_call.rx`, `fulfill_call_body.rx`, `fulfill_call_tail.rx`, `fulfill_value.rx`, `step.rx`, and `link_step.rx`, clearing all remaining `$in.builder` `subsequent_ref`/`borrowed_input` and `$ctx.push_loop_param.builder` `shared_storage` conflicts.
2. **`main` Analyzer & Linker Modules (`-3`: `signature_next.rx 2->0`, `transforms/complete.rx 1->0`, 5 files)**:
    - Removed `pending: FunctionRow[]` from `packages/compiler/src/zx/modules/link/signature/batch_request.zx` and merged `pending: $in.rows` directly in `packages/compiler/src/zx/modules/link/artifact/signature_next.rx` (`2 -> 0`).
    - Returned `work: work.omit(["state"])` from `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/transforms/prepare.zx` (`publish.zx` accepts `Output.Omit("state")`) and added `<Else>` in `complete.rx`, killing `$in` liveness across `prepare` (`1 -> 0`).
3. **`execution` Constraints & Uniqueness Fixpoint (`-2`: `mod_step.rx 1->0`, `fixpoint_step.rx 1->0`, 5 files)**:
    - Removed `bindings` from `packages/compiler/src/rx/analysis/project/constraints/infer/flow/build_expr_req.zx`, attached `$ctx.flow_effect.flow.bindings` directly on `flow_eval` in `mod_step.rx`, and nested `<Else>` (`1 -> 0`).
    - Narrowed `packages/genz/src/analysis/uniqueness/flow/solve/fixpoint_body.zx` to `Pick("popped") & { functions: Bodies }` -> `Pick("index", "source")`, attached `environment` and `rows` directly on `fixpoint_visit` in `fixpoint_step.rx` with `<Else>`, and used `in.memo == null ? null : copy(in.memo)` in `fixpoint_detach.zx` (`1 -> 0`).

- **Reverted Zero-Effect Sub-Edits (Cleanly Restored Before Final Build & Verification)**:
    - `pipeline/resume.zx` (`1 -> 1`), `prepare/flow/{model.zx,apply.rx,visit.rx}` (`1 -> 1`), and `verification/execution/engine/graph/define.zx` (`1 -> 1`) had 0 net conflict reduction and were cleanly restored via `git checkout --` prior to final `w256-stage1` rebuild, smoke, census, and test verification.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`25 -> 13`, `-12`, `-98.4%` vs `807` Baseline)

| Manifest    | Wave 255 | Wave 256 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |        9 |        6 |      -3 |
| `execution` |       16 |        7 |      -9 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |   **25** |   **13** | **-12** |

- **By File Extension**: `.zx` `7`, `.rx` **`6`** (`18 -> 6`, `-12`).
- **By Operation**: `mutating call` **`10`** (`22 -> 10`), `list.push` `2`, `list update` `1`, `list.pop` `0`.
- **By Reason**: `subsequent_ref` **`7`** (`15 -> 7`), `borrowed_input` **`5`** (`6 -> 5`), `shared_storage` **`1`** (`4 -> 1`), `loop_capture` `0`, `alias_binding` `0`.
- **Exact Remaining 13 Conflicts**:
    - **`main` (`6`)**: `zx/analysis/semantic/resolving/tagged_union.zx:123` (`item.state.scratch.names`, `subsequent_ref`), `intersect.zx:85` (`in`, `borrowed_input`), `object.zx:34` (`in.scratch.names`, `borrowed_input`), `select.zx:119` (`in`, `borrowed_input`), `zx/analysis/analyzer/expressions/traversal/pipeline/resume.zx:97` (`work.state.local.expressions`, `subsequent_ref`), `zx/analysis/analyzer/contracts/advance.rx` (`$in.work.state.types`, `borrowed_input`).
    - **`execution` (`7`)**: `rx/analysis/inference/resolve/apply_index.zx:40` (`started.buckets`, `subsequent_ref` [RSS-sensitive]), `rx/analysis/inference/assignment/validation/loop_step.rx` (`$in.resolver`, `subsequent_ref`), `rx/analysis/project/signatures/loop_step.rx` (`$in.resolver`, `subsequent_ref`), `rx/analysis/project/prepare/flow/apply.rx` (`$ctx.place`, `shared_storage`), `verification/execution/engine/graph/define.zx:64` (`state.table`, `subsequent_ref`), `genz/analysis/iteration/result/apply/finish_transfer.rx` (`$in.cursor.history`, `borrowed_input`), `genz/analysis/scope/bindings/prepare_scope.rx` (`$in`, `subsequent_ref`).

## 3. Verification Gates (`w256-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`, final `w256-stage1`):
    - Run 1: `wall=8.34s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1911ms, emit 3806ms, write 279ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=7.23s`, `max_rss=249MB`, `bin=10.89MB` (`infer 1999ms, emit 4408ms, write 265ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../../.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` -> exited `0`.
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../../.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` -> exited `0`.
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../../.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` -> exited `0`.
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=+0`, `EFF_RX_ZX=+85`, `unref=0`).
