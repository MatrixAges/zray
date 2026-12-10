# Wave 249: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3n (Shallow-Tagged CSR `out_held` Precision)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w249-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 compiler precision wave (`PROD_ZIG NET = 0`, 13 `.zx` files — 10 modified + 3 new helpers, 2 new contract tests in `packages/test/tests/ownership/returns_test.zig`, no `stage0` promotion)

## 1. Design & Buffer-Capacity Optimization

1. **Shallow-Tagged CSR `out_held` (`shallow_edge_bit = 0x80000000`)**:
    - Previously, `!in.context.contents` (`writes` / shallow) propagation across calls (`uniqueness/flow/body/invocation.zx`) fell back to `contents: true` `out_held` gated only by canonical `listType`, causing false write taints whenever a callee borrowed an element from a nested container (`u8[][]` / `string[]`) and stored it into a distinct returned container of the same type.
    - Lowered the CSR header/slot threshold from `out_count >= 2` to `out_count >= 1` (`flow/memo/compatible.zx`, `sites/call_slot_held.zx`, `flow/body/{invocation,slot_held}.zx`), tracked per-slot `contents: false` reachability via `slot_shallow.zx` alongside deep reachability, and encoded shallow edges in CSR `out_held` with `shallow_edge_bit = 2147483648` (`const.zx`, `slot_absorb.zx`, `slot_check.zx`, `slot_step.zx`).
    - Bumped uniqueness memo magic (`uniqueness/memo/disk/const.zx`: `v22 -> v23`) and backend fingerprint domain (`backends/zig/fingerprint/const.zx`: `v99 -> v100`).
    - Added two ownership regression tests in `packages/test/tests/ownership/returns_test.zig` verifying both shallow nested element non-tainting and direct passthrough write conflict reporting.
2. **Eliminating Per-Slot `.cap` Stripping (`892 MB -> 318 MB -> 247–248 MB`)**:
    - Returning custom anonymous `typ_*` structs across `slot_shallow`, `slot_absorb`, and `seeded` initially stripped buffer `.cap` to `0` (`fromSlice(..., 0)`), forcing repeated `allocator.dupe` allocations inside `05b_basis_joined` (`892 MB` initial, `318 MB` intermediate).
    - Constrained `slot_shallow` to return `State`, `slot_absorb`/`slot_overflow` to return `SlotState`, restored `seeded` to its 3-field `State` slice shape, and merged shallow edge encoding + flag clearing into a single `return loop(...)` in `slot_absorb.zx`. Confirmed zero per-slot `fromSlice(..., 0)` / `typ_` capacity stripping in emitted `mod_oa3hmwr7.zig` and `mod_2g70mnpt.zig`, restoring peak smoke RSS to **`247–248 MB`**.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`100 -> 75`, `-25`, `-90.7%` vs `807` Baseline)

| Manifest    | Wave 248 | Wave 249 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       31 |       17 |     -14 |
| `execution` |       69 |       58 |     -11 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **100** |   **75** | **-25** |

- **By File Extension**: `.zx` **`24`** (`28 -> 24`, `-4`), `.rx` **`51`** (`72 -> 51`, `-21`).
- **By Operation**: `mutating call` `64` (`89->64`), `list update` `7` (`7->7`), `list.push` `4` (`4->4`), `list.pop` `0` (`0->0`).
- **By Reason**: `subsequent_ref` `45` (`59->45`: `main 8`, `execution 37`), `borrowed_input` `16` (`23->16`: `main 4`, `execution 12`), `shared_storage` `13` (`16->13`: `main 5`, `execution 8`), `loop_capture` `1` (`2->1`: `main 0`, `execution 1`), `alias_binding` `0`.
- **Remaining Top 15 Files (`40` of `75`)**:
    1. `genz/analysis/statements/traversal/execute/next_action.rx` (`5`)
    2. `rx/dependency_graph/reference/scan.zx` (`4`)
    3. `rx/analysis/program/lower/fulfill_call_body.rx` (`4`)
    4. `genz/analysis/entry/public/arena/parameters.zx` (`4`, blocked on `copy(u8[][])` SEGV fix)
    5. `genz/analysis/tasks/parallel/execute/run.rx` (`4`)
    6. `genz/analysis/iteration/workflow/execute/advance.rx` (`3`)
    7. `zx/modules/link/artifact/signature_next.rx` (`2`)
    8. `rx/analysis/program/statements/traversal/advance.zx` (`2`)
    9. `rx/analysis/project/constraints/infer/effect_task.rx` (`2`)
    10. `rx/analysis/project/constraints/infer/flow_expr.rx` (`2`)
    11. `genz/analysis/uniqueness/flow/body/analyze.rx` (`2`)
    12. `genz/analysis/host/cli/input/stdin_mode.zx` (`1`)
    13. `zx/analysis/semantic/resolving/tagged_union.zx` (`1`)
    14. `zx/analysis/semantic/resolving/intersect.zx` (`1`)
    15. `zx/analysis/semantic/resolving/object.zx` (`1`)

## 3. Verification Gates (`w249-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.58s`, `max_rss=247MB`, `bin=10.89MB` (`infer 1844ms, emit 3804ms, write 257ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.47s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1877ms, emit 3778ms, write 260ms`), `STAGE1_SMOKE=PASS`
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`).
