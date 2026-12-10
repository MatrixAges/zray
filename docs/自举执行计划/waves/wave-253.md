# Wave 253: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3r (`inline/rebuild` / `construction` / `public/state` / `update/evaluate` / `uniqueness/flow/body` / `parallel/execute` Decoupling)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w253-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 24 `.zx`/`.rx` files modified, no `stage0` promotion)

## 1. Scope & Changes (7 Effective Groups; 2 Zero-Effect Groups Reverted)

1. **`packages/genz/src/analysis/inline/rebuild.zx`** (`inline/apply.zx` `1 -> 0` in `main`):
    - Replaced `const symbols = bodySymbols(address)` with `copy(bodySymbols(address))`, removing in-place mutation of `in.program`'s symbol table across unit rebuilds while keeping `smoke_stage1.py` peak RSS unchanged at `248 MB` (confirming `apply_index.zx` alone caused the Wave 252 RSS spike).
2. **`packages/compiler/src/rx/analysis/inference/construction/project.rx` (`1 -> 0`)**:
    - Omitted `"proj_keys"` and `"proj_spreads"` from `$in.state` on the `update`, `reject_message`, and `application/run` paths after `projection/step` consumes them.
3. **`packages/compiler/src/rx/analysis/inference/construction/projection/advance.rx` (`1 -> 0`)**:
    - Returned `keys: [], spreads: []` in `state` on both `done: true` returns while emitting the live `keys` and `spreads` exclusively via `result` (`project.rx` only reads `$ctx.step.result.{keys, spreads}` when `done: true`).
4. **`packages/genz/src/analysis/entry/public/state/prepare.zx`** (`view.rx` `1 -> 0`):
    - Switched `parameters.value.with(1, in.input_type)` to `copy(parameters.value).with(1, in.input_type)` so `prepare` does not mutate `$in.inner.parameters.value` in place while `view.rx` retains `$in`.
5. **`packages/genz/src/analysis/collections/update/evaluate.rx` (`1 -> 0`)**:
    - Omitted `"target"` and `"index"` on `$in.cursor` and `"spans"` on `$in.cursor.target` after `bind_operand` consumes `$in.cursor.target.spans`.
6. **`packages/genz/src/analysis/uniqueness/flow/body/{calls.zx, writes.zx, text.rx, analyze.rx}` (`2 -> 0`)**:
    - Narrowed `calls.zx` (`FlowInput.Pick("body", "text_held")`), `writes.zx` (`FlowInput.Pick("body", "written")`), and `text.rx` inputs, passed a stub `Flow.Summary` with empty `text_held`/`written`/`read` to `slot_held`, and reassembled `current` after `text` and `written` finish for `reads`.
7. **`packages/genz/src/analysis/tasks/parallel/execute/` (`run.rx` `4 -> 3`)**:
    - Narrowed `eval`/`evaluation` inputs across `transform/{run.rx, phase.zx}`, `loop/{run.rx, input.zx, next_step.zx, wrap_sa.zx}`, `call/{mat.rx, mat_in.zx, run.rx, build.zx}`, `string_append/{run.rx, emit.zx}`, and `map/{run.rx, emit.zx}` and passed `$in.omit(...)` from `parallel/execute/run.rx`, clearing `$in.transform` cleanly (`$in.core_expressions` in `loop/run` + `$in` in `unwrap_scope` remain for Wave 254).

- **Reverted Zero-Effect Groups**:
    - Cleanly reverted `transforms/{publish.zx, complete.rx}` (`$in` shifted to `$in.frames`, `1 -> 1`) and `prepare/flow/{model.zx, apply.rx, visit.rx}` (`$ctx.place` held via `$ctx.previous`, `1 -> 1`) before final verification.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`50 -> 42`, `-8`, `-94.8%` vs `807` Baseline)

| Manifest    | Wave 252 | Wave 253 |  Delta |
| ----------- | -------: | -------: | -----: |
| `main`      |       10 |        9 |     -1 |
| `execution` |       40 |       33 |     -7 |
| `io`        |        0 |        0 |      0 |
| `host`      |        0 |        0 |      0 |
| **Total**   |   **50** |   **42** | **-8** |

- **By File Extension**: `.zx` **`16`** (`17 -> 16`, `-1`), `.rx` **`26`** (`33 -> 26`, `-7`).
- **By Operation**: `mutating call` `34` (`42->34`), `list update` `6`, `list.push` `2`, `list.pop` `0`.
- **By Reason**: `subsequent_ref` `24` (`27->24`: `main 5`, `execution 19`), `borrowed_input` `11` (`14->11`: `main 4`, `execution 7`), `shared_storage` `6` (`8->6`: **`main 0`**, `execution 6`), `loop_capture` `1` (`main 0`, `execution 1`), `alias_binding` `0`.
- **Remaining Top Files (`22` of `42`)**: `fulfill_call_body.rx` (`4`), `arena/parameters.zx` (`4`), `iteration/workflow/execute/advance.rx` (`3`), `parallel/execute/run.rx` (`3`), `signature_next.rx` (`2`), `traversal/advance.zx` (`2`), and 24 single-conflict files (`resolving/{tagged_union,intersect,object,select}.zx`, `pipeline/resume.zx`, `transforms/complete.rx`, `contracts/advance.rx`, etc.).

## 3. Verification Gates (`w253-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`, post-revert):
    - Run 1: `wall=7.76s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1905ms, emit 3823ms, write 260ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.54s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1896ms, emit 3816ms, write 267ms`), `STAGE1_SMOKE=PASS`
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`, `unref=0`).
