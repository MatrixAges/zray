# Wave 242: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3g (`< 200` Sub-Milestone via Linearized AST/VM Chains)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w242-stage1/bin/zxc-bootstrap` (`10.95 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, no `stage0` promotion)

## 1. Scope & Changes (19 `.zx` Files, All Remaining Conflicts `0`)

1. **Leaf Cascade-Breaker (`packages/compiler/src/zx/analysis/semantic/types/index/update.zx`)**:
    - Wrapped `copy(previous.hashes)` on the slow rehash path (`extend(...)`), clearing `resolving/host.rx` (`2 -> 0`) and downstream `$in.base_index` borrows.
2. **Linear Non-Optional AST / Store / VM Chains (8 `.zx` files)**:
    - `packages/genz/src/analysis/parallel/worker/fields.zx` (`3 -> 0`), `body.zx` (`3 -> 0`), `packages/genz/src/analysis/parallel/emit/worker_item.zx` (`3 -> 0`), `packages/genz/src/analysis/functions/signature/parameters.zx` (`3 -> 0`): Replaced nullable `Node?` + state-selection ternaries with linear non-optional `Node` threading and pre-saved scalar IDs.
    - `packages/genz/src/analysis/store/request/factory/slot.zx` (`3 -> 0`), `packages/genz/src/analysis/collections/pop/nonempty.zx` (`3 -> 0`), `packages/genz/src/analysis/store/transaction/sparse_publish.zx` (`3 -> 0`), `packages/compiler/src/verification/execution/engine/vm/step_contract_loop.zx` (`3 -> 0`): Linearized `acq -> init_val`, `pair -> origin -> values -> value`, non-optional `Binding` / `DefineOut`, and scalar ID extraction.
3. **Builder, VM & Codec Cleanup (10 `.zx` files)**:
    - `packages/genz/src/analysis/invocation/execution/adapt_argument.zx` (`3 -> 0`): Explicitly copied `borrowed.parts` and split `value` fields before `adapted` to break input aliasing.
    - `packages/compiler/src/zx/analysis/analyzer/statements/pattern/run.zx` (`3 -> 0`): Applied `work.frames` update before `project(...)` / push.
    - `packages/compiler/src/verification/execution/engine/vm/step_modular_call.zx` (`3 -> 0`): Extracted `got_val` / `got_safe` from `vm.evals` prior to popping in `vm_cur`.
    - `packages/genz/src/analysis/host/json_codec/decode/{list_open,optional_open}.zx` (`2+2 -> 0`): Added `SavedScope = Scope.Omit("state")` so `emp_sc`/`outer`/`lp_sc`/`scope` drop aliased `Scope.state` before return.
    - `packages/genz/src/analysis/gateway/host/{defer,wrapped}.zx` (`2+1 -> 0`) & `packages/genz/src/analysis/growth/declarations/wrapper.zx` (`2 -> 0`): Replaced shared array bindings with scalar `offset` + direct branch-local `.push(...)`.
    - `packages/genz/src/analysis/inline/expression/inline_done.zx` (`2 -> 0`) & `packages/genz/src/analysis/transform/collect/compact.zx` (`2 -> 0`): Threaded `sroa.state` linearly and constructed fresh `empty({})` tables per statement call.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`244 -> 195`, `-49`, `-75.8%` vs `807` Baseline)

| Manifest    | Wave 241 | Wave 242 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       95 |       80 |     -15 |
| `execution` |      149 |      115 |     -34 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **244** |  **195** | **-49** |

- **By Operation**: `mutating call` `174` (`210->174`), `list.push` `12` (`21->12`), `list update` `8` (`9->8`), `list.pop` `1` (`4->1`).
- **By Reason**: `subsequent_ref` `117` (`140->117`), `borrowed_input` `37` (`39->37`), `shared_storage` `35` (`59->35`), `loop_capture` `6` (`6->6`).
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
    12. `genz/analysis/collections/update/buffer.rx` (`3`)
    13. `backends/hardware/construction/lower/binary.zx` (`3`)
    14. `genz/analysis/iteration/workflow/execute/advance.rx` (`3`)
    15. `genz/analysis/state/keys.zx` (`2`)

## 3. Verification Gates (`w242-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.40s`, `max_rss=260MB`, `bin=10.95MB` (`infer 1910ms, emit 3619ms, write 259ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.48s`, `max_rss=260MB`, `bin=10.95MB` (`infer 1891ms, emit 3728ms, write 269ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`380/380` passed** (`29/29` steps: `test 39/39`, `zx-frontend-tests 320/320`, `zx-integration-tests 21/21`).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`358/358` passed** (`ownership-contracts` `122/122`, `store-transactions` `236/236`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`35/35` passed** (`zx-runtime-tests` `31/31`, `zx-store-tests` `4/4`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=+0`, `EFF_RX_ZX=+51`, `new_files=0`, `unref=0`, `micro_wrap=0`).
