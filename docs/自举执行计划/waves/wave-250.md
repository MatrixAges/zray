# Wave 250: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3o (Dead Temporary Call Borrow Contention Refinement)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w250-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 compiler precision wave (`PROD_ZIG NET = 0`, 9 `.zx` files — 7 modified + 2 new helpers, 3 new contract tests in `packages/test/tests/ownership/returns_test.zig`, no `stage0` promotion)

## 1. Scope & Changes

1. **Consumer-Aware Temporary Call Contention & Read-Only Liveness (`uniqueness/sites/*`)**:
    - Added `packages/genz/src/analysis/uniqueness/sites/slot_arg_contests.zx` and `call_slot_contests.zx`, and updated `contested.zx` so that a prior `Role.argument` call (such as wrapping fields into a temporary request struct) does not falsely contest a later consumer `left` when every use `k` of the aliasing output slots in CSR `out_held` is mutually exclusive with `left`, a `Role.observe` finishing strictly before `left`, or a `Role.argument` to a `return_only`, non-holding, non-writing callee finishing strictly before `left`.
    - Added `include_reads: bool` to `slot_live_shallow.zx` and `call_slot_held.zx` (`call_slot_live.zx` keeps `include_reads: true`; `role.zx` and `iteration_site_consumes.zx` pass `include_reads: false` so read-only `Role.observe` or `return_only` non-holding/non-writing downstream argument uses no longer cause `slot_usage.zx` to mark the outer call itself as `Usage.Shared`).
    - Bumped backend fingerprint domain (`packages/compiler/src/backends/zig/fingerprint/const.zx`: `v100 -> v101`).
    - Added 3 ownership contract tests in `packages/test/tests/ownership/returns_test.zig` verifying positive zero-conflict behavior (no `zx_weaken` and exact `24` runtime output) plus negative conflict preservation when the temporary wrapper is read after the mutating call or held by another callee across the mutation.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`75 -> 74`, `-1`, `-90.8%` vs `807` Baseline)

| Manifest    | Wave 249 | Wave 250 |  Delta |
| ----------- | -------: | -------: | -----: |
| `main`      |       17 |       17 |      0 |
| `execution` |       58 |       57 |     -1 |
| `io`        |        0 |        0 |      0 |
| `host`      |        0 |        0 |      0 |
| **Total**   |   **75** |   **74** | **-1** |

- **By File Extension**: `.zx` **`24`**, `.rx` **`50`** (`51 -> 50`, `-1`).
- **By Operation**: `mutating call` `63` (`64->63`), `list update` `7`, `list.push` `4`, `list.pop` `0`.
- **By Reason**: `subsequent_ref` `45` (`main 8`, `execution 37`), `borrowed_input` `15` (`16->15`: `main 4`, `execution 11`), `shared_storage` `13` (`main 5`, `execution 8`), `loop_capture` `1` (`main 0`, `execution 1`), `alias_binding` `0`.
- **Site Checker Self-Check**: `SITES_CONFLICTS = 0`.
- **Remaining Top 15 Files (`40` of `74`)**: `next_action.rx` (`5`), `reference/scan.zx` (`4`), `fulfill_call_body.rx` (`4`), `arena/parameters.zx` (`4`), `parallel/execute/run.rx` (`4`), `iteration/workflow/execute/advance.rx` (`3`), `signature_next.rx` (`2`), `traversal/advance.zx` (`2`), `effect_task.rx` (`2`), `flow_expr.rx` (`2`), `body/analyze.rx` (`2`), `stdin_mode.zx` (`1`), `tagged_union.zx` (`1`), `intersect.zx` (`1`), `object.zx` (`1`).

## 3. Verification Gates (`w250-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.62s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1865ms, emit 3812ms, write 257ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.53s`, `max_rss=247MB`, `bin=10.89MB` (`infer 1877ms, emit 3835ms, write 259ms`), `STAGE1_SMOKE=PASS`
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`).
