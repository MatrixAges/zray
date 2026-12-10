# Wave 258: P0 Strict Annotation-Free Lifecycle Model — Full-Workspace `TOTAL=0` Ownership Cleanliness + Default Hard Compile Error Enforcement

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w258-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership completeness & hard-error enforcement wave (`PROD_ZIG +79/-35 NET=+44`, `MAX_SINGLE=+36 <= 50`, `EFF_RX_ZX=+27`, `unref=0`)

## 1. Changes Implemented

1. **`genz` `StoreGet` `written`-Walk Precision (`cli` `96 -> 16`)**:
    - `packages/genz/src/analysis/uniqueness/flow/body/step.zx`: Excluded `ExpressionKind.StoreGet` from triggering `every: true` during the `!tracking && !contents` (`written`) walk (keeping `every: true` on `StoreGet` for `held` and `read`), because `<Store>` slots are already isolated from `Definition.Input` parameters via `store_backed` / `store_getters`. Immediately cleared `80` false-positive `cli`/`pkgs` conflicts (`96 -> 16`) while keeping `test-stores` and all `compiler/*` manifests green.
2. **Remaining Workspace Conflicts Cleared (`cli` / `pkgs` `16 -> 0`)**:
    - `packages/cli/src/package/store/cache/stamp/sort_entries.zx`: Wrapped `items: copy(in)` before in-place insertion `.with(...)` sort (`walk_step.zx` `1->0`).
    - `packages/cli/src/cli/configuration/format_index/append.zx`: Scoped `{ parts, frames }` destructuring into `if (closing)` and switched `opening` indent lookup to `advanced.frames[depth - 1].indent` after `beforeValue(render)` (`2->0`).
    - `packages/cli/src/cli/project/scopes/rules/admission/modules.zx`: Assigned `state.index = claimed.index` unconditionally after `claim(...)` (`1->0`).
    - `packages/cli/src/cli/abi/plan/append.zx`: Consumed destructured `{ state, alias }` into `loop` and returned `result.state.{aliases,conflicts}.push(...)[0]` when `!result.found` (`2->0`).
    - `packages/cli/src/cli/rx/collection/enqueue.zx`: Split `required` / `!required` branches explicitly so `state.work.required` and `state.work.seen` do not alias across `claim(...)` (`3->0`).
    - `packages/cli/src/cli/watch/observation/scan_input.zx` & `scan_row.rx`: Narrowed `scan_input` input to `ScanRow.Pick("rows", "index")` so `<Call fn="scan_input">` does not touch `updates` (`1->0`).
    - `packages/pkgs/src/graph/walk.zx`: Copied `initial_marks` (`copy(initial_marks)`) when non-null before DFS mark mutation (`lock_document/validate.rx` `1->0`).
    - `packages/cli/src/package/install/fresh/edges.rx` & `closure.rx`: Returned `$ctx.dependency.paths` on restart in `edges.rx`, passed `$ctx.edges.paths` to `reset_closure`, used `...$in.omit(["paths"])`, and nested `<Else>` branches (`2->0`).
    - `packages/cli/src/cli/library/stage/write.rx`: Used `...$in.omit(["cursor"])`, nested `<Else>`, and set `cursor: $ctx.write` in `Stage.Phase.Resources` (`1->0`).
    - `packages/cli/src/cli/rx/execution/backend/environment.zx`: Wrapped `copy(in.entries).push(...)[0]` so backend env prep never taints `$in.environment` (`rx/execution/backend/run.rx` `1->0`).
    - `packages/cli/src/cli/rx/checking/project/group_calls.zx`: Short-circuited `calls.length == 0` and copied `buckets: copy(in.buckets)` when non-empty (`rx/checking/project/run.rx` `1->0`; earlier `model`/`graph`/`run`/`step` edits cleanly reverted).
3. **Default-On Ownership Conflict Hard Compile Error**:
    - `packages/genz/src/zx/render.zig`: Extracted `analyzeFromAnalysis` and exported `analyzeOwnershipConflictsConcurrent` and `analyzeOwnershipConflictsFromAnalysis` (`+21/-9`, `+13` net).
    - `packages/compiler/build/shared_generation.zig`: Converted `auditOwnership` to **default-on hard error** (`error.OwnershipConflict`) using post-compact `analyzeOwnershipConflictsConcurrent` inside a temporary page-backed arena (`ZXC_CHECK_OWNERSHIP=0` to disable; `1`/`audit` to also print `[ownership-audit]` summary). (Net `-5` lines in `shared_generation.zig`.)
    - `packages/compiler/src/verified_compile.zig`: Added `check_ownership: bool = true` to `Options`; `checkRequirements` now rejects any ownership conflict as `Diagnostic` (`.code = .ownership`, `"error[ownership-conflict]: ..."`), covering `zxc build`, `zxc run`, `zxc <file.zx|rx>`, `zxc watch`, `compileProjectVerified`, `compileProjectModulesVerified`, `emitModulesVerified`, and `emitLibraryVerified`, with leak-free `arena_issue` / `takeDiagnostic` handling verified under `std.testing.allocator` (`+36` net).
    - `packages/cli/src/cli/loop_copy.zig`: Enabled strict ownership checking by default in `zxc check` (`runCheck`, `0` net).
    - `packages/test/tests/ownership/returns_test.zig`: Added 3 end-to-end tests covering default `compileProjectVerified` / `compileProjectModulesVerified` rejection, explicit `copy(...)` / exclusive passing, and `<Store>`-mutating + `$in`-reading RX zero-conflict soundness.

## 2. Full-Workspace Verification & Post-Inline Observation

| Manifest                     | Entries | Mode=`default`        | Mode=`ZXC_CHECK_OWNERSHIP=audit` |
| ---------------------------- | ------: | --------------------- | -------------------------------- |
| `compiler/execution.json`    |       — | `rc=0`, `conflicts=0` | `total=0` (`0/0/0/0/0`)          |
| `compiler/host.json`         |       — | `rc=0`, `conflicts=0` | `total=0` (`0/0/0/0/0`)          |
| `compiler/io.json`           |       — | `rc=0`, `conflicts=0` | `total=0` (`0/0/0/0/0`)          |
| `compiler/main.json`         |       — | `rc=0`, `conflicts=0` | `total=0` (`0/0/0/0/0`)          |
| `cli/manifest.json` (`pkgs`) |       3 | `rc=0`, `conflicts=0` | `total=0` (`0/0/0/0/0`)          |
| `cli/manifest.json` (`cli`)  |     150 | `rc=0`, `conflicts=0` | `total=0` (`0/0/0/0/0`)          |

- **`w258-stage1` `smoke_stage1.py` (default env, NO `ZXC_CHECK_OWNERSHIP` override)**:
    - Run 1: `wall=11.30s`, `max_rss=249MB`, `bin=10.89MB` (`infer 6244ms, emit 3825ms, write 279ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=10.85s`, `max_rss=249MB`, `bin=10.89MB` (`infer 6281ms, emit 3793ms, write 264ms`), `STAGE1_SMOKE=PASS`
- **Test Suites & Smoke (`-Dstage0=w235-stage2`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-ownership-contracts test-stores` -> **`130/130` `ownership-contracts` + all `test-stores` passed with 0 leaks (`exit 0`)**.
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test` -> `exit 0`; rebuilt `zxc` CLI passed end-to-end negative/positive check (`zxc check`, `zxc build`, `CLI_DEFAULT_HARD_ERROR_SMOKE=PASS`).
    - `packages/pkgs`: `zig build` -> `exit 0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`MAX_SINGLE=+36 <= 50`, `SEED_NET=+0`, `EFF_RX_ZX=+27`, `unref=0`).
- **Diagnostic Note for Wave 259 (`zx_weaken` Retirement + Optimization)**:
    - Piloting `checkLibraryOwnership` post-`prepareWithWorkspace` in `library.zig` ran in `5.32s / 237MB` (`smoke_stage1.py`), but exposed `17` (`main.json`) and `63` (`execution.json`) synthetic uniqueness drops introduced by IR inlining (`prepareWithWorkspace` merges symbol tables / replaces facade dispatchers with inline `UnionMatch`es). Ownership conflict checking was therefore kept pre-inline (`shared_generation.zig` post-compact concurrent, adding `+0 MB` RSS and `+4.36s` `infer` due to running `function_analysis` twice without sharing its memo — scheduled for memo sharing / optimization when retiring `zx_weaken` in Wave 259).
