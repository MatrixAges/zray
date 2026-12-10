# Wave 240: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3e (`host -> 0` & Top `.zx` Hotspots Cleanup)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w240-stage1/bin/zxc-bootstrap` (`11.03 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, no `stage0` promotion)

## 1. Scope & Changes (13 `.zx` Files, All Remaining Conflicts `0`)

1. **Fingerprint Optional Write Helper (`core/ir/fingerprint/write_step.zx` [new, 48L], `core/ir/fingerprint/block.zx`)**:
    - Extracted sequential optional section writes into `writeStep` so `block.zx` iteration remains within `arm_frame_budget`.
2. **Concat / Sort / Alias Decoupling (11 `.zx` files)**:
    - `packages/genz/src/analysis/partition/cache/workflow/commands.zx`: Removed shared `executable`, switched to explicit `copy(in.arguments)` and `[in.zig].concat(arguments)[0]`.
    - `packages/compiler/src/rx/analysis/project/contracts/render.zx`: Chained `.concat(...)` directly on `state.out`, eliminating mutable `prefix` aliasing.
    - `packages/compiler/src/zx/analysis/analyzer/contracts/initial.zx`: Wrapped `aliases.names` and `aliases.ids` with explicit `copy(...)`.
    - `packages/genz/src/analysis/uniqueness/flow/solve/visit_input.zx`: Replaced 5 `empty.concat(...)[0]` idioms with explicit `copy(...)` and removed `empty`/`empty_out`.
    - `packages/genz/src/analysis/types/definitions/keys.zx`: Converted ternary to `match` using `copy(in.names).sort()[0]`.
    - `packages/genz/src/analysis/types/state/plan.zx`: Applied `ordered: copy(result.names).sort()[0]`.
    - `packages/genz/src/analysis/map_runtime/declarations/ast/wrapper.zx` & `packages/genz/src/analysis/arena_runtime/declarations/ast/wrapper.zx`: Eliminated aliased `values` binding, tracking scalar `offset` and pushing directly on `s.extra.<field>`.
    - `packages/genz/src/analysis/collections/update/choice.zx`: Split `if (plain == null)` branch cleanly to eliminate cross-branch `context`/`first`/`second` aliases.
    - `packages/compiler/src/zx/analysis/semantic/resolving/shell_commit.zx`: Passed `{ ...in.state, delta: updated_delta }` to `fail(...)`.
    - `packages/compiler/src/zx/analysis/semantic/normalizing/normalize_recursive.zx`: Split `init_items`/`init_mapping`, removed unused `input: in`, wrapped `copy(cur.full_mapping)` in `padded`, and applied unconditional `cur.delta`/`cur.origins` update before `if (res.conflict)`.

### Deferred Isolation Finding (`arena/parameters.zx`)

- `packages/genz/src/analysis/entry/public/arena/parameters.zx` (`4` remaining conflicts) was initially modified with `copy(parameters.name).with(0, ...)` etc., which triggered a deterministic OOM allocation-failure test crash in `packages/compiler` `zx-integration-tests` (`style.format_test.test.integration: compilation frees all allocations at every failure point`, `Segmentation fault at address 0x1034c76f9`).
- Binary search across all 14 candidate files isolated `parameters.zx` as the sole trigger; reverting `parameters.zx` back to `HEAD` restored `packages/compiler` (`380/380` pass). Left at `HEAD` in Wave 240 for dedicated root-cause inspection in a follow-up wave.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`373 -> 325`, `-48`, `-59.7%` vs `807` Baseline)

| Manifest    | Wave 239 | Wave 240 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |      150 |      114 |     -36 |
| `execution` |      221 |      211 |     -10 |
| `io`        |        0 |        0 |       0 |
| `host`      |        2 |        0 |      -2 |
| **Total**   |  **373** |  **325** | **-48** |

- **By Operation**: `mutating call` `282` (`295->282`), `list.push` `30` (`49->30`), `list update` `9` (`11->9`), `list.pop` `4` (`4->4`), `list.concat` `0` (`10->0`), `list.sort` `0` (`2->0`), `list.splice` `0` (`2->0`).
- **By Reason**: `subsequent_ref` `193`, `shared_storage` `75`, `borrowed_input` `49`, `loop_capture` `8`.
- **Top 15 Remaining Files**:
    1. `verification/execution/engine/pool/default_val.zx` (`8`)
    2. `verification/execution/engine/pool/skolem.zx` (`7`)
    3. `genz/analysis/tasks/parallel/execute/run.rx` (`7`)
    4. `rx/analysis/program/control/write/table.zx` (`5`)
    5. `genz/analysis/tasks/parallel/execute/object_run.rx` (`5`)
    6. `genz/analysis/statements/traversal/execute/next_action.rx` (`5`)
    7. `zx/analysis/semantic/construct_type.rx` (`4`)
    8. `rx/dependency_graph/reference/scan.zx` (`4`)
    9. `lint/syntax/expression_shape.zx` (`4`)
    10. `genz/analysis/host/json_codec/decode/object_open.zx` (`4`)
    11. `zx/analysis/analyzer/analyze_module.rx` (`4`)
    12. `rx/analysis/inference/unify/advance.rx` (`4`)
    13. `rx/analysis/program/lower/fulfill_call_body.rx` (`4`)
    14. `genz/analysis/entry/public/arena/parameters.zx` (`4`)
    15. `verification/execution/engine/ops/binary.zx` (`4`) / `verification/execution/engine/vm/step_iter.zx` (`4`) / `backends/hardware/construction/dag/binary.zx` (`4`)

## 3. Verification Gates (`w240-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.89s`, `max_rss=260MB`, `bin=11.03MB` (`infer 1943ms, emit 4005ms, write 274ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=7.11s`, `max_rss=261MB`, `bin=11.03MB` (`infer 1943ms, emit 4214ms, write 309ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`380/380` passed** (`29/29` steps).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`358/358` passed** (`ownership-contracts` `122/122`, `store-transactions` `236/236`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> **`35/35` passed** (`zx-runtime-tests` `31/31`, `zx-store-tests` `4/4`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=+0`, `EFF_RX_ZX=+27`, `new_files=1`, `unref=0`, `micro_wrap=0`).
