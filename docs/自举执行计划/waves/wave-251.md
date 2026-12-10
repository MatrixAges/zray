# Wave 251: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3p (Zero-Copy `stdin_mode` / `sparse_setup` / `selection/lower` / `register` / `effect_task` / `reference/scan` Decoupling)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w251-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 8 `.zx`/`.rx` files — 7 modified + 1 new helper `scan_step.zx`, zero added copies, no `stage0` promotion)

## 1. Scope & Changes (6 Effective Groups, 8 `.zx`/`.rx` Files)

1. **`packages/genz/src/analysis/host/cli/input/stdin_mode.zx` (`1 -> 0`)**:
    - Narrowed `Output.outer` from `Scope` to `Scope.Omit("state")` and emitted `outer: outer.omit(["state"])` (`stdin.zx` only reads `parent_tags`/`parent_offsets`).
2. **`packages/genz/src/analysis/statements/emit/sparse_setup.zx` (`1 -> 0`)**:
    - Narrowed `Output.scopes` to `Scope.Omit("state")[]` and omitted `"state"` from `[supported, executing, aligned]` (`sparse_finish.zx` already supplies `state:` on every `...scopes[i]`).
3. **`packages/compiler/src/zx/analysis/analyzer/expressions/selection/lower.zx` (`1 -> 0`)**:
    - Hoisted `target_type` and `target_kind` before `if (reusable(...))` and moved the binding/append path under `else`.
4. **`packages/compiler/src/backends/zig/function_files/register.rx` (`1 -> 0`)**:
    - Removed the duplicate `$in.initializers.count != 0` branch and duplicate trailing meta block because `initializers.zx` already returns `in.files` unchanged when `count == 0`.
5. **`packages/compiler/src/rx/analysis/project/constraints/infer/effect_task.rx` (`2 -> 1`)**:
    - Passed `parallels: $ctx.apply_task_output.parallels` instead of `$in.flow.parallels` to `bind/push_parallel`.
    - Note: bisecting against `execution.json` showed that replacing the `bind/pick_bindings` calls with two-branch `<Return>`s in `flow_expr.rx`/`effect_call_bind.rx`/`effect_task.rx` triggered a pre-existing RX project solver `type_mismatch` in `task_captures/layout/plan.rx:18:46`, and 3 zero-effect edits (`pipeline/resume.zx`, `transforms/{publish.zx,complete.rx}`, `graph/define.zx`) were reverted cleanly.
6. **`packages/compiler/src/rx/dependency_graph/reference/{model.zx, scan_step.zx, scan.zx}` (`4 -> 0`)**:
    - Added `ScanState` in `model.zx` and extracted single-step traversal into `scan_step.zx`, destructuring `in.state` into standalone locals and merging `no_pop` paths so `facts`, `events`, and `parents` mutate linearly without self-aliasing (`scan.zx` `4 -> 0`, `list.push 4->2`, `list update 7->6`).

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`74 -> 65`, `-9`, `-91.9%` vs `807` Baseline)

| Manifest    | Wave 250 | Wave 251 |  Delta |
| ----------- | -------: | -------: | -----: |
| `main`      |       17 |       10 |     -7 |
| `execution` |       57 |       55 |     -2 |
| `io`        |        0 |        0 |      0 |
| `host`      |        0 |        0 |      0 |
| **Total**   |   **74** |   **65** | **-9** |

- **By File Extension**: `.zx` **`17`** (`24 -> 17`, `-7`), `.rx` **`48`** (`50 -> 48`, `-2`).
- **By Operation**: `mutating call` `57` (`63->57`), `list update` `6` (`7->6`), `list.push` `2` (`4->2`), `list.pop` `0`.
- **By Reason**: `subsequent_ref` `40` (`45->40`: `main 4`, `execution 36`), `borrowed_input` `16` (`15->16`: `main 5`, `execution 11`), `shared_storage` `8` (`13->8`: `main 1`, `execution 7`), `loop_capture` `1` (`main 0`, `execution 1`), `alias_binding` `0`.
- **Remaining Top 10 Files (`32` of `65`)**: `next_action.rx` (`5`), `fulfill_call_body.rx` (`4`), `arena/parameters.zx` (`4`), `parallel/execute/run.rx` (`4`), `iteration/workflow/execute/advance.rx` (`3`), `signature_next.rx` (`2`), `traversal/advance.zx` (`2`), `flow_expr.rx` (`2`), `body/analyze.rx` (`2`), `stdin_mode`/`scan` cleared (`0`). Remaining `.zx` (`17`) is just `arena/parameters.zx` (`4`) + `traversal/advance.zx` (`2`) + `11` single-conflict `.zx` files.

## 3. Verification Gates (`w251-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`, post-revert):
    - Run 1: `wall=7.58s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1872ms, emit 3853ms, write 260ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.56s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1898ms, emit 3831ms, write 270ms`), `STAGE1_SMOKE=PASS`
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`, `unref=0`).
