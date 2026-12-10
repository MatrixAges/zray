# Wave 257: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3v (4-Manifest Ownership Conflicts Cleared `13 -> 0` / `-100%`)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w257-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 20 modified `.zx`/`.rx` files + 1 deleted obsolete helper, zero-effect sub-edits reverted before final build, no `stage0` promotion yet)

## 1. Root Causes Fixed & Scope (20 Modified + 1 Deleted `.zx`/`.rx` Files)

1. **`main` Track (`6 -> 0` conflicts, 9 files)**:
    - **`resolving/object.zx` & `resolving/tagged_union.zx` (`2 -> 0`)**: Added optional `start?: u64` to `packages/compiler/src/zx/analysis/semantic/resolving/contains.zx` and passed `state.scratch.names` / `item.state.scratch.names` directly with `start`, eliminating `.slice(...)` borrows across `replace(...)` and `object.zx`/`tagged_union.zx` push chains.
    - **`resolving/operations/fields.zx` (`intersect.zx` `1 -> 0` & `select.zx` `1 -> 0`)**: Copied sliced `field_names` (`strings.copy`) and `field_types` inside `fields.zx` via an explicit index loop so `fields.zx` no longer holds `in.tables.delta.field_names` (`text_held = false`, `held = false`). (Reverted zero-effect initial edits in `intersect.zx` and `select.zx`.)
    - **`pipeline/resume.zx` (`1 -> 0`)**: Hoisted `value_type` before `symbol(...)` in the `PipelineInput` branch so the prior expression-table lookup did not stay tied to `work.state.local.expressions`.
    - **`contracts/advance.rx` (`1 -> 0`)**: Decomposed `Publication` in `contracts/model.zx` and `publish.zx` so `advance.rx` passes `work.omit(["state"])`, `state.omit(["types"])`, and `types.omit(["delta", "delta_index", "nominal_delta"])` directly to `publish`, preventing `$in.work.state.types` borrow contention.
2. **`execution` Non-RSS Track (`6 -> 0` conflicts, 10 modified + 1 deleted file)**:
    - **`prepare/flow/apply.rx` (`1 -> 0`, `shared_storage -> 0`)**: Removed duplicate `cursor` from `VisitState.pending_call` in `prepare/flow/model.zx` (attaching `$ctx.step.cursor` in `visit.rx`), reordered `payload/plan` before `place`, and nested `<Else>` across both conditionals in `apply.rx`.
    - **`scope/bindings/prepare_scope.rx` (`1 -> 0`)**: Built an outer-slice shallow copy `copied_names` inside `packages/genz/src/analysis/scope/names.zx` (keeping inner `u8[]` slices safe for `expr_scratch`), eliminating direct mutation of `in.names`.
    - **`iteration/result/apply/finish_transfer.rx` (`1 -> 0`)**: Removed `history` from `transfer_request.zx`, passed `history: $in.cursor.history` directly to `../../transfer/execute`, updated `advance_transfer` with `$in.cursor.omit(["history", "pending"])` + `history: $ctx.append`, and nested `<Else>` branches.
    - **`verification/execution/engine/graph/define.zx` (`1 -> 0`)**: Removed the stale `previous == in.file` borrow branch from `verification/graph/identity.zx`, computed `Lookup` + `width` directly inside `define.zx` (bypassing `workflow/prepare.zx` and `typed_lookup.zx` `text_held` wrappers), early-returned `def == null`, and removed unreferenced `packages/compiler/src/verification/graph/workflow/prepare.zx` via `git rm`.
    - **`{validation,signatures}/loop_step.rx` (`2 -> 0`)**: Replaced `prepare([in.tables.base, previous])`'s early `return previous` alias in `zx/analysis/semantic/constructing/host_lookup.zx` with direct `extend` + `capacityFor` + `rechain` calls on the rebuild path, and nested `<Else>` across all 4 `Resolve.StepKind` branches in `validation/loop_step.rx` and `signatures/loop_step.rx`.
3. **Phase 2 Isolated RSS-Gated Pilot — `rx/analysis/inference/resolve/apply_index.zx` (`1 -> 0` with `0` RSS Regression)**:
    - Replaced `started.buckets[insertion.slot]` (already computed before resize/reuse by `link.zx:16`) with `insertion.head`, clearing the final conflict in the compiler while **keeping peak smoke RSS at `246–247 MB`** (`host_lookup.zx` + `loop_step.rx` `<Else>` prevented the Wave 245/252 `+140 MB` shared-bucket copy regression).

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`13 -> 0`, `-13`, **`-807` / `-100.0%`** vs Baseline)

| Manifest    | Wave 256 | Wave 257 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |        6 |        0 |      -6 |
| `execution` |        7 |        0 |      -7 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |   **13** |    **0** | **-13** |

- **By File Extension**: `.zx` **`0`** (`7 -> 0`), `.rx` **`0`** (`6 -> 0`).
- **By Operation & Reason**: ALL categories (`mutating call`, `list.push`, `list update`, `list.pop`, `subsequent_ref`, `borrowed_input`, `shared_storage`, `loop_capture`, `alias_binding`) = **`0`**.

## 3. Verification Gates (`w257-stage1`)

- **Phase 1b Check (`13 -> 1`, before `apply_index.zx`)**: `smoke_stage1.py` `wall=7.58s, max_rss=247MB, bin=10.89MB` (`STAGE1_SMOKE=PASS`); census `TOTAL=1` (`main 0`, `execution 1 [apply_index.zx]`, `io 0`, `host 0`).
- **Phase 2 Final Verification (`w257-stage1`, `TOTAL=0`)**:
    - `scripts/smoke_stage1.py` Run 1: `wall=7.71s`, `max_rss=246MB`, `bin=10.89MB` (`infer 1866ms, emit 3802ms, write 262ms`), `STAGE1_SMOKE=PASS`
    - `scripts/smoke_stage1.py` Run 2: `wall=7.25s`, `max_rss=247MB`, `bin=10.89MB` (`infer 1908ms, emit 4543ms, write 278ms`), `STAGE1_SMOKE=PASS`
    - 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census: **`TOTAL=0`** (`main 0`, `execution 0`, `io 0`, `host 0`).
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../../.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` -> exited `0`.
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../../.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` -> exited `0`.
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../../.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` -> exited `0`.
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=+0`, `EFF_RX_ZX=+85`, `unref=0`).
