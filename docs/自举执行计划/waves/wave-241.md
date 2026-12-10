# Wave 241: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3f (Leaf Cascade-Breakers & Top `.zx` Hotspots)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w241-stage1/bin/zxc-bootstrap` (`11.03 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, no `stage0` promotion)

## 1. Scope & Changes (18 `.zx`/`.rx` Files, All Remaining Conflicts `0`)

1. **Leaf Cascade-Breakers (7 files)**:
    - `packages/compiler/src/zx/analysis/semantic/types/index/prepare.zx`: Wrapped `copy(previous.hashes)` inside `extend([...])` (grow/rehash path only), making `prepare` / `constructing/host_lookup` read-only on `in.base_index` and clearing downstream `$in` / `base_index` cascades (`construct_type.rx` `4->0`, `resolving/host.rx` `3->0`, `merging/register.rx` `2->0`, `source_signature/analyze.rx`, etc.).
    - `packages/compiler/src/zx/analysis/semantic/constructing/normalize.zx`: Changed `Kind.ErrorSet => copy(in.names).sort()[0]`.
    - `packages/compiler/src/zx/analysis/semantic/constructing/fields/sort.zx`: Wrapped `copy(in.names)` and `copy(in.types)` at loop entry.
    - `packages/compiler/src/zx/analysis/constants/declarations/initialize.zx`: Switched conditional array selection to `match` with `copy(imports.names)` / `copy(imports.values)`.
    - `packages/genz/src/analysis/object_update/emit/value_name.zx`: Wrapped `copy(in.target_name)` before `.concat(...)`, breaking the downstream `$ctx.object_source` cascade (`object_run.rx` `5->0`).
    - `packages/compiler/src/rx/analysis/inference/unify/pop_cursor.zx` & `packages/compiler/src/rx/analysis/inference/unify/advance.rx`: Switched `pop_cursor` from `.splice(0, ..., [])[1]` to `.pop()[0]` while returning `{ cursor, snapshot }`, eliminating post-pop `$in.cursor.frames[...]` reads in `advance.rx` (`4->0`).

2. **Verification Engine Hotspots (7 files)**:
    - `packages/compiler/src/verification/execution/engine/pool/default_val.zx` (`8->0`) & `packages/compiler/src/verification/execution/engine/pool/skolem.zx` (`7->0`): Wrapped initial borrowed input (`pool: copy(in.pool)` / `st: copy(in.state)`) and replaced optional `tag_res: Output?` branch writes with unconditional `tagged` assignment (`s.pool = tagged.pool` / `s.st = tagged.state`).
    - `packages/compiler/src/verification/execution/engine/ops/optional_binary.zx` & `packages/compiler/src/verification/execution/engine/ops/binary.zx` (`4->0`): Guarded optional operators `0 | 6 | 7` in `binary.zx` with an early `return optionalBinary(...)`, removing nullable fallthrough on `state`.
    - `packages/compiler/src/verification/execution/engine/vm/step_iter.zx` (`4->0`), `push_union_arm.zx` (`step_union_match.zx` `3->0`), & `step_iter_next.zx`: Wrapped `env: copy(f.env)` in `setBinding(...)` where `f` stays live on the VM stack.

3. **Compiler / Lint / Genz Top `.zx` Hotspots (4 files)**:
    - `packages/compiler/src/rx/analysis/program/control/write/table.zx` (`5->0`): Split the 8-branch `base_table` loop (`2^8 > arm_frame_budget`) into two sequential 4-branch loops (`2^4 = 16 << 192`).
    - `packages/lint/src/syntax/expression_shape.zx` (`4->0`): Rewrote `next != null` update to assign `state.stack` exclusively vs resetting `state.equal = false; state.stack = []`.
    - `packages/compiler/src/backends/hardware/construction/dag/binary.zx` (`4->0`): Read `simp.result.builder` unconditionally (`simplify.zx` already passes `builder` on miss).
    - `packages/genz/src/analysis/host/json_codec/decode/object_open.zx` (`4->0`): Introduced `SavedScope = Scope.Omit("state")` for `emp_sc`, `outer`, and `lp_sc` return fields so aliased `Scope.state` handles are dropped before returning.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`325 -> 244`, `-81`, `-69.8%` vs `807` Baseline)

| Manifest    | Wave 240 | Wave 241 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |      114 |       95 |     -19 |
| `execution` |      211 |      149 |     -62 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **325** |  **244** | **-81** |

- **By Operation**: `mutating call` `210` (`282->210`), `list.push` `21` (`30->21`), `list update` `9` (`9->9`), `list.pop` `4` (`4->4`).
- **By Reason**: `subsequent_ref` `140` (`193->140`), `shared_storage` `59` (`75->59`), `borrowed_input` `39` (`49->39`), `loop_capture` `6` (`8->6`).
- **Top 15 Remaining Files** (no file left above `5` conflicts!):
    1. `genz/analysis/statements/traversal/execute/next_action.rx` (`5`)
    2. `genz/analysis/tasks/parallel/execute/run.rx` (`5`)
    3. `rx/dependency_graph/reference/scan.zx` (`4`)
    4. `zx/analysis/analyzer/analyze_module.rx` (`4`)
    5. `rx/analysis/program/lower/fulfill_call_body.rx` (`4`)
    6. `genz/analysis/entry/public/arena/parameters.zx` (`4`, deferred OOM SEGV root-cause)
    7. `zx/ownership/runtime/execute/statements.zx` (`3`)
    8. `zx/analysis/analyzer/statements/pattern/run.zx` (`3`)
    9. `zx/analysis/analyzer/expressions/traversal/utilities/finish.rx` (`3`)
    10. `zx/modules/source_signature/declarations.rx` (`3`)
    11. `rx/analysis/program/statements/traversal/advance.zx` (`3`)
    12. `rx/analysis/inference/solve/apply_seq.rx` (`3`)
    13. `genz/analysis/parallel/worker/fields.zx` (`3`)
    14. `genz/analysis/parallel/worker/body.zx` (`3`)
    15. `genz/analysis/store/request/factory/slot.zx` (`3`)

## 3. Verification Gates (`w241-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.85s`, `max_rss=260MB`, `bin=11.03MB` (`infer 1890ms, emit 3872ms, write 274ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.61s`, `max_rss=263MB`, `bin=11.03MB` (`infer 1894ms, emit 3884ms, write 264ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`380/380` passed** (`29/29` steps: `test 39/39`, `zx-frontend-tests 320/320`, `zx-integration-tests 21/21`).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`358/358` passed** (`ownership-contracts` `122/122`, `store-transactions` `236/236`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`35/35` passed** (`zx-runtime-tests` `31/31`, `zx-store-tests` `4/4`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=+0`, `EFF_RX_ZX=+27`, `new_files=0`, `unref=0`, `micro_wrap=0`).
