# Wave 243: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3h (RX State Handoffs, Remaining Multi-Conflict `.zx` Modules & `bridge.zig` Comptime Quota)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w243-stage1/bin/zxc-bootstrap` (`10.92 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = +1` in `packages/compiler/build/partition/bridge.zig`, no `stage0` promotion)

## 1. Scope & Changes (15 `.zx`/`.rx` Files + `bridge.zig` 1-Line Comptime Fix)

1. **RX Boundary State Decoupling (4 files)**:
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/utilities/{publish.zx, finish.rx}`: Changed `publish.zx` `work: Output.Omit("state")` and passed `work: $in.omit(["state"])` at all 3 `publish` call sites in `finish.rx`. (`finish.rx` retains 3 `$in.frames` conflicts because `request` reads `$in` while `publish` pops `work.frames.imported`; tracked for Wave 244).
    - `packages/genz/src/analysis/collections/update/{choice.zx, buffer.rx}` (`buffer.rx 3->0`): Moved `context: Context` out of `Candidate` args in `choice.zx` (`first: Candidate.Omit("context")`, `plain?: Candidate.Omit("context")`) and passed `$ctx.{grow,duplicate}.context` explicitly from `buffer.rx`.
2. **Compiler & Verification Engine `.zx` Modules (3 files)**:
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/pipeline/placeholder.zx` (`2->0`): Updated `fail` branch `work` to `{ ...in, state: captured.state }`.
    - `packages/compiler/src/zx/analysis/analyzer/expressions/calls/dispatch.zx` (`2->0`): Switched post-`capture` returns from `in.state` to `capture.state`.
    - `packages/compiler/src/verification/execution/engine/driver.zx` (`2->0`): Inlined fresh `[]` literals instead of reusing shared `empty_str` / `empty_u64` / `empty_viols` / `empty_rets` across `init_state` and `runVm` calls.
3. **Genz `.zx` Modules (8 files)**:
    - `packages/genz/src/analysis/state/keys.zx` (`2->0`): Wrapped `copy(current.prefix)` and `copy(prefix)` before `.push(...)`.
    - `packages/genz/src/analysis/statements/destructure/projection.zx` (`2->0`): Returned updated `expression_{tags,offsets}` and `statement_{tags,offsets}` on early invalid return.
    - `packages/genz/src/analysis/iteration/mutation/prepare.zx` (`2->0`), `packages/genz/src/analysis/external/invoke.zx` (`2->0`), `packages/genz/src/analysis/state/list/emit_owned.zx` (`2->0`): Converted nullable `Node?` branches to linear non-optional `Node` threading.
    - `packages/genz/src/analysis/scope/reuse/plan.zx` (`2->0`): Used `runPlan(copy(in))` before fallback re-plan.
    - `packages/genz/src/analysis/collections/splice/in_place.zx` (`2->0`): Replaced shared `empty_body` with fresh `{ tags: [], offsets: [] }` literals.
    - `packages/genz/src/analysis/gateway/routing/emit_node.zx` (`2->1`): Made `open(cond.state.statements)` conditional via `match` (`body_start` resolved; recursive `in.trie` remains `1`).
4. **Partition Comptime Quota Fix (`packages/compiler/build/partition/bridge.zig`)**:
    - Added `@setEvalBranchQuota(std.math.maxInt(u32));` to `Scoped(...).exportAs` so ~125+ exported thunks inside one `comptime { ... }` partition root block (`execution/part_2/root.zig`) do not hit Zig's default `1000` backwards-branch quota.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`195 -> 171`, `-24`, `-78.8%` vs `807` Baseline)

| Manifest    | Wave 242 | Wave 243 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       80 |       74 |      -6 |
| `execution` |      115 |       97 |     -18 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **195** |  **171** | **-24** |

- **By Operation**: `mutating call` `152` (`174->152`), `list.push` `10` (`12->10`), `list update` `8` (`8->8`), `list.pop` `1` (`1->1`).
- **By Reason**: `subsequent_ref` `100` (`117->100`), `borrowed_input` `37` (`37->37`), `shared_storage` `29` (`35->29`), `loop_capture` `5` (`6->5`).
- **Top 15 Remaining Files**:
    1. `genz/analysis/statements/traversal/execute/next_action.rx` (`5`)
    2. `genz/analysis/tasks/parallel/execute/run.rx` (`5`)
    3. `rx/dependency_graph/reference/scan.zx` (`4`)
    4. `zx/analysis/analyzer/analyze_module.rx` (`4`)
    5. `rx/analysis/program/lower/fulfill_call_body.rx` (`4`)
    6. `genz/analysis/entry/public/arena/parameters.zx` (`4`, deferred OOM SEGV root-cause)
    7. `zx/ownership/runtime/execute/statements.zx` (`3`)
    8. `zx/analysis/analyzer/expressions/traversal/utilities/finish.rx` (`3`)
    9. `zx/modules/source_signature/declarations.rx` (`3`)
    10. `rx/analysis/program/statements/traversal/advance.zx` (`3`)
    11. `rx/analysis/inference/solve/apply_seq.rx` (`3`)
    12. `backends/hardware/construction/lower/binary.zx` (`3`)
    13. `genz/analysis/iteration/workflow/execute/advance.rx` (`3`)
    14. `zx/modules/link/artifact/signature_next.rx` (`2`)
    15. `zx/modules/native/delivery/run.rx` (`2`)

## 3. Verification Gates (`w243-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.23s`, `max_rss=278MB`, `bin=10.92MB` (`infer 1870ms, emit 3576ms, write 271ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.32s`, `max_rss=264MB`, `bin=10.92MB` (`infer 1882ms, emit 3580ms, write 281ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`380/380` passed** (`29/29` steps: `test 39/39`, `zx-frontend-tests 320/320`, `zx-integration-tests 21/21`).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`358/358` passed** (`ownership-contracts` `122/122`, `store-transactions` `236/236`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`35/35` passed** (`zx-runtime-tests` `31/31`, `zx-store-tests` `4/4`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=+1` in `bridge.zig`, `EFF_RX_ZX=+31`, `new_files=0`, `unref=0`, `micro_wrap=0`).
