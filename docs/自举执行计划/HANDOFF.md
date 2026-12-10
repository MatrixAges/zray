# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 232 = P0 Step B Pilot 3 Phase 1: fixed CLI `zxc check --check-ownership` `.rx` entrypoint dispatch & cross-file `resolveSource` attribution in `packages/cli/src/cli/loop_copy.zig`, added opt-in `ZXC_CHECK_OWNERSHIP=1|strict` `auditOwnership` hook in `packages/compiler/build/shared_generation.zig`, verified `smoke_stage1.py` **`7.03s / 245 MB / 10.97 MB`**, live `.rx` `<Loop>` & 2-file `.zx` diagnostics, and completed 4-manifest full-repo ownership conflict baseline census: `total=807` [`main=452`, `execution=353`, `io=0`, `host=2`]; `w231-stage2` remains line-1 default `stage0`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w231-stage2/bin/zxc-bootstrap` (`w231-stage2`, `10.94 MB` / `11,469,968 B`, SHA-256 `b4f09b611a0f094c92addac0ddd933223bd0c3a16f2878e749a68cd3b69ae181`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- **`docs/zx_namespace_consolidation_plan.md` (User Immediate Priority for Next Wave)**:
    - **`[ ]` Phase 1 (Wave A — Immediate Next)**: Consolidate Tier 1 top-level generated runtime primitives (`ZxSlice`/`ZxMap`/`ZxSet`/`ZxArena`/`zxAllocate`/`zxReserve`/`zxReserveExclusive`/`zxRenew`/`zxConvert*`/`zxCopy*`) into `pub const zx = struct { ... };`, eliminate hardcoded `"zxConvert"` `noinline` string matching via AST `function_noinline` (or `InlineHint`), unify `runtime/ref.zx`, update 3 precomputed AST node-count offsets, update `type_shards/root_scope.zx` & fingerprint domain, update test assertions, and verify 3-stage fixpoint + perf/RSS.
    - **`[ ]` Phase 2 (Wave B — Independent Wave)**: Consolidate Store `Request`/`Adapter` protocol methods into `T.zx.*` + `@hasDecl` in `has_method.zx`.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Mechanism 1 (Step A Pilots 1–2e-4 + `.omit([...])`)**
        - **`[x]` Mechanism 4 (Step B Pilot 2 / Wave 231 + Wave 232 CLI/census wiring)**: `compiler.loop_copy.analyzeOwnershipConflicts`/`formatConflict`, `zxc check --check-ownership` (including `.rx` & cross-file attribution), and `ZXC_CHECK_OWNERSHIP=1|strict` bootstrap audit hook.
        - **`[ ]` Mechanism 3 (Step A Pilots 3a–3c done; Pilot 3d remaining `ListOperation` loop temporaries)**.
        - **`[ ]` Step B Pilot 3 (Phase 1 census done in Wave 232 -> Phase 2 resumes after `zx_namespace_consolidation_plan.md`)**: Baseline census `807` (`main=452`, `execution=353`, `io=0`, `host=2`: `subsequent_ref=377`, `shared_storage=331`, `borrowed_input=75`, `loop_capture=24`, `alias_binding=0`; top files: `core/error_effects/materialize.zx`, `genz/analysis/uniqueness/.../retain.zx`, `tasks/parallel/execute/run.rx`) ready for false-positive tightening + `copy(...)` migration + hard-error enforcement & `zx_weaken` retirement.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 232 Summary & Verified Metrics

- **Scope**:
    - `packages/cli/src/cli/loop_copy.zig`: Added `.rx` entrypoint short-circuit (`std.mem.endsWith(u8, path, ".rx")` -> `rx/preparation/project.zig`), `resolveSource` (`Warning.function_index -> program.functions.files[idx]` source text lookup), and shared `reportProgram`.
    - `packages/compiler/build/shared_generation.zig`: Added opt-in `auditOwnership` controlled by `ZXC_CHECK_OWNERSHIP=1|strict` (zero overhead when unset/`0`), printing conflict lines + `[ownership-audit]` reason totals across `contract.program` + `contract.types`.
- **Verified Checks (`w231-stage2` promoted `stage0`)**:
    - `smoke_stage1.py` (with new `packages/compiler/zig-out/bin/zxc-bootstrap`): **`wall=7.03s / max_rss=245 MB / bin=10.97 MB`** (`infer 1900ms, emit 3914ms, write 297ms`, `STAGE1_SMOKE=PASS`).
    - Live CLI `--check-ownership` (`packages/cli/zig-out/bin/zxc`):
        - `.rx` `<Loop>` `step.zx`: `step.zx:17:19: error[ownership-conflict]: list.push on 'in.items' cannot consume exclusively because 'snap' is still live at line 23...` (`exit=1`); clean `copy(in.items)` variant `exit=0`.
        - 2-file `.zx` (`entry.zx` -> `helper.zx`): `helper.zx:6:17: error[ownership-conflict]: list.push on 'in' cannot consume exclusively because 'in' is still live at line 8...` (`exit=1`).
    - 4-Manifest Ownership Conflict Census (`ZXC_CHECK_OWNERSHIP=1`):
        - `main.json`: `total=452` (`subsequent_ref=212`, `alias_binding=0`, `loop_capture=19`, `borrowed_input=37`, `shared_storage=184`)
        - `execution.json`: `total=353` (`subsequent_ref=165`, `alias_binding=0`, `loop_capture=3`, `borrowed_input=38`, `shared_storage=147`)
        - `io.json`: `total=0`
        - `host.json`: `total=2` (`loop_capture=2`)
        - Aggregate kinds (`807`): `mutating call=597`, `list.push=93`, `list.concat=88`, `list.splice=12`, `list update=11`, `list.pop=4`, `list.sort=2`.

## 3. Next Wave Priority (Wave 233)

1. **`docs/zx_namespace_consolidation_plan.md` Phase 1 (Wave A — Tier 1 Runtime Primitives -> `pub const zx = struct { ... };`)**:
    - Step 1: Add structured AST `function_noinline` (removing hardcoded `"zxConvert"` check in `packages/genz/src/printer/declaration/function.zx`) and create unified `packages/genz/src/analysis/runtime/{const,ref}.zx` (`zx.<member>` vs `zx_abi.zx.<member>`).
    - Step 2: Wrap Tier 1 primitives inside `pub const zx = struct { ... };` (or `const zx = struct { ... };` in single-module mode, keeping exported members `pub` and internal helpers non-`pub`), update 3 precomputed AST node-count offsets (`list_nodes`, `definitions/construct`, `abi/span`), replace hardcoded `"ZxSlice"`/`"ZxMap"`/`"ZxSet"` strings, update `type_shards/root_scope.zx` & `fingerprint/const.zx`, and update the 8 test files + shadowing test.
    - Step 3–4: Incremental `stage1`, targeted ownership/map_set/loop_string_copy/tagged_union/bytes_index tests, `smoke_stage1.py` verification (`pub const zx = struct`, `pub noinline fn convert(`, 0 old flat runtime symbols, `<= 12s / 1200MB / 13MB`), then 3-stage fixpoint (`stage1 == stage2 == stage3`) + promote `stage2`.
2. **Wave 234+**: `docs/zx_namespace_consolidation_plan.md` Phase 2 (Wave B: Store `Request.zx`/`Adapter.zx`), then resume P0 Step B Pilot 3 Phase 2 (tightening false positives in `retain.zx`/`materialize.zx` patterns, migrating real snapshots to `copy(...)`, and retiring `zx_weaken`).
