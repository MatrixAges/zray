# Wave 252: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3q (Zero-Copy `known` / `step_defaults` / `lower` Stores / `constraints/infer` / `sorting` / `update_boxes` / `next_action` Decoupling)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w252-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 20 `.zx`/`.rx` files modified + 1 obsolete helper `bind/pick_bindings.zx` deleted, zero added copies, no `stage0` promotion)

## 1. Scope & Changes (7 Effective Zero-Copy Groups)

1. **`packages/compiler/src/rx/analysis/inference/known/{resume.zx, advance.rx}` (`1 -> 0`)**:
    - Narrowed `resume.zx` to `Cursor.Omit("table")` (it never reads `table`), passed `$in.omit(["table"])` from `advance.rx`, and reattached `table: $in.table` on the fallthrough return.
2. **`packages/compiler/src/rx/analysis/inference/solve/step_defaults.rx` (`1 -> 0`)**:
    - Omitted `"classes_state"` from `$in.outcome.cursor` on `reject_node`, `register_payload`, and the fallthrough `cursor` update after `assignment/classes/create` consumes `$in.outcome.cursor.classes_state`.
3. **`packages/compiler/src/rx/analysis/program/lower/{with_stores.zx, fulfill_call_stores.rx, append_getters.zx, fulfill_call.rx}` (`2 -> 0`)**:
    - Narrowed `with_stores.zx` and `append_getters.zx` inputs to `BuilderState.Omit("stores")` and omitted `"stores"` from `$in.builder` / `$ctx.getter_spec.builder` after `../store/bind` consumes `.stores` (`mapping` failure branches reattach `stores: $ctx.bind.slots`).
4. **`packages/compiler/src/rx/analysis/project/constraints/infer/{bind/push_seq.zx, flow_expr.rx, effect_call_bind.rx, effect_task.rx}` + removed `bind/pick_bindings.zx` (`4 -> 0`)**:
    - Folded `accepted: u64` directly into `bind/push_seq.zx` (`if (in.accepted == 0) return in.bindings`), eliminating `bind/pick_bindings.zx` and removing the shared `$ctx.truncate_bindings` / `$ctx.apply_task_output.bindings` reference across `flow_expr.rx` (2 sites), `effect_call_bind.rx` (1 site), and `effect_task.rx` (1 site) without introducing multi-branch `<Return>`s in `.rx`.
5. **`packages/genz/src/analysis/sorting/expression/{retain_name.zx, published.zx, execute.rx}` (`1 -> 0`)**:
    - Narrowed `retain_name.zx` to `Build.Pick("expressions", "variables", "name_slot")` and `published.zx` to `[u32, StatementSpan]` (`$ctx.build.root`), freeing `$ctx.build.name` / `$ctx.build.expressions` / `$ctx.build.variables` from holding the rest of `$ctx.build` live.
6. **`packages/genz/src/analysis/object_update/emit/{boxed_values.zx, update_boxes.rx}` (`1 -> 0`)**:
    - Narrowed `boxed_values.zx` input to `Cursor.Pick("source", "box_progress")` and omitted `"box_progress"`/`"boxes"` on subsequent `$in.cursor` updates in `update_boxes.rx`.
7. **`packages/genz/src/analysis/statements/traversal/execute/{advance.zx, execute_rows.rx, resume_scope.rx, next_action.rx}` (`5 -> 0`)**:
    - Narrowed `advance.zx` input to `Output.Omit("state")` and `execute_rows.rx` input to `Execution.ScheduleWalk.Omit("pause", "effects")`, moved the `Schedule.Action.Open` check ahead of `action_input` (reading `offsets`/`counts` directly from `$in.plan` and passing `$in.omit(["symbols"])` into `resume_scope`), omitted `"state"`/`"symbols"` around `step` / `locals/close` / `advance`, and read `scope_checkpoints` from `$ctx.step.state`.

- **Bisection & RSS Guardrail Notes**:
    - Tested `copy(bodySymbols(address))` in `packages/genz/src/analysis/inline/rebuild.zx` (which cleared `inline/apply.zx` `1->0`) and `started.buckets[insertion.slot]` hoisting in `rx/analysis/inference/resolve/apply_index.zx` (which cleared `apply_index.zx` `1->0`), but binary bisection showed `rebuild.zx`'s eager deep `zx.copy` and `apply_index.zx`'s in-place mutation of shared `current.buckets` pushed `main.json` `smoke_stage1.py` peak RSS from `248 MB` to `388–389 MB` (`> 275 MB` gate). Both were reverted cleanly, restoring `248 MB` (`STAGE1_SMOKE=PASS`), and deferred to targeted Wave 253 fixes.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`65 -> 50`, `-15`, `-93.8%` vs `807` Baseline)

| Manifest    | Wave 251 | Wave 252 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       10 |       10 |       0 |
| `execution` |       55 |       40 |     -15 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |   **65** |   **50** | **-15** |

- **By File Extension**: `.zx` **`17`**, `.rx` **`33`** (`48 -> 33`, `-15`).
- **By Operation**: `mutating call` `42` (`57->42`), `list update` `6`, `list.push` `2`, `list.pop` `0`.
- **By Reason**: `subsequent_ref` `27` (`40->27`: `main 5`, `execution 22`), `borrowed_input` `14` (`16->14`: `main 4`, `execution 10`), `shared_storage` `8` (`main 1`, `execution 7`), `loop_capture` `1` (`main 0`, `execution 1`), `alias_binding` `0`.
- **Remaining Top 15 Files (`31` of `50`)**: `fulfill_call_body.rx` (`4`), `arena/parameters.zx` (`4`), `parallel/execute/run.rx` (`4`), `iteration/workflow/execute/advance.rx` (`3`), `signature_next.rx` (`2`), `traversal/advance.zx` (`2`), `body/analyze.rx` (`2`), and 22 single-conflict `.zx`/`.rx` files (`tagged_union.zx`, `intersect.zx`, `object.zx`, `select.zx`, `pipeline/resume.zx`, `transforms/complete.rx`, `inline/apply.zx`, `contracts/advance.rx`, etc.).

## 3. Verification Gates (`w252-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`, post-bisection):
    - Run 1: `wall=6.56s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1898ms, emit 3838ms, write 267ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.62s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1891ms, emit 3858ms, write 275ms`), `STAGE1_SMOKE=PASS`
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`, `unref=0`).
