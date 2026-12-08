# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 203 = `SH2-B`/`SH2-C` `LowerParallel` absorption of traversal, transform, scope, iteration literals, task start & invocation execution; 6 `.zig` deleted, 10 facade ops retired)
> **Baseline Commit**: pending Wave 203 push on `master` (parent: `06bafe093`, Wave 202)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap` (`w198-stage2`, `12.00 MB`, SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig` (`-604L`), `packages/genz/src/zx/string_append.zig` (`-1,099L`), and `packages/genz/src/zx/map_runtime.zig` (`-2,044L`).
    - Checked **`[x]`** in `SH4-E`: `packages/compiler/src/rx/analysis/inference/object_closure/replay.zig` (`-347L`) & `packages/compiler/src/rx/analysis/inference/bindings.zig` (`-75L`).
    - Retired in `SH2-A` / `SH2-D` (Wave 202): `node/import_module.zig` (`-164L`), `zx/uniqueness/ahead.zig` (`-501L`), `zx/uniqueness/work.zig` (`-203L`); `driver.zig` & `visits.zig` slimmed (`-111L` / `-141L`).
    - Retired in `SH2-B` / `SH2-C` (Wave 203): `zx/statements/traversal/host.zig` (`-205L`), `zx/transform/execution.zig` (`-235L`), `zx/scope.zig` (`-217L`), `zx/scope/reuse.zig` (`-96L`), `zx/value_call/locals.zig` (`-119L`), and `zx/invocation/execute.zig` (`-295L`); slimmed `iteration_value/root.zig` (`-38L`), `expression_map.zig` (`-36L`), `lower.zig` (`-9L`).
    - Next high-leverage targets in `packages/genz/src/` and `packages/compiler/src/`:
        - `SH2-A` / `SH2-B` / `SH2-C` / `SH2-E` / `SH2-F`: `genz/src/node/{import_payloads,columns}.zig`, `genz/src/zx/{render,construction/publication,state_value/*,iteration,types,modules,module/execution/frame}.zig`.
        - `SH-3.1` / `SH-3.2` / `SH-4.2` / `SH-4.3`: `compiler/src/zx/modules/` (`link/`, `artifact/`, `parse_cache/`, `execution/`) or `compiler/src/rx/analysis/{inference/types,project/constraints,prepare,flow}.zig`.

## 2. Wave 203 Summary (`SH2-B`/`SH2-C` `LowerParallel` Absorption of Traversal, Transform, Scope, Iteration Literals, Task Start & Invocation Execution)

- **Pilot (`traversal/host.zig` & `transform/execution.zig`, `-440L`)**:
    - Physically `git rm` `zx/statements/traversal/host.zig` (`-205L`) and `zx/transform/execution.zig` (`-235L`), retired `DirectAstRange`, `MembersGet`, `ExecuteStatementTraversal`, `ExecuteTransform`; added `WalkPause.Binding` symbol synchronization and slimmed `functions/body.zig` (`+22L`), `growth.zig` (`+38L`), `members.zig` (`+27L`).
- **`Scope`, Reuse & Non-Iteration Value Block Locals (`-432L`)**:
    - Physically `git rm` `zx/scope.zig` (`-217L`), `zx/scope/reuse.zig` (`-96L`), `zx/value_call/locals.zig` (`-119L`), retired `LowerScopeBindings` and `ValueBlockRegister`, absorbed `.ValueScope`/`.BufferedScope` and `expressions.extra` `Scope` decoding into `LowerParallel` (`scope/{start,resume,dispatch,run}`) + `scope/bindings/run.rx`, and added `ScopeGuard` (`context.zig` `+45L`) + `toggleMutable`/`restoreScope` (`scope.zig` `+38L`).
- **`Iteration.Literals`, `lowerOperands`, `LowerIterationCall` & `ExecuteTaskStart`**:
    - Added `expressions/evaluate/{lit_next,lit_out,lit_step,lit_run,lit_eval}`, `tasks/parallel/execute/{pending/get_task,task_in,task_out,task_run}`, updated `buffered.rx`, removed `Iteration.Literals` (`iteration_value/root.zig` `-38L`) and `lowerOperands` (`expression_map.zig` `-36L`), and retired `IterationLiterals`, `LowerIterationCall`, and `ExecuteTaskStart`.
- **Invocation Execution & Borrowed Materialization (`-295L`)**:
    - Physically `git rm` `zx/invocation/execute.zig` (`-295L`) and retired `LowerInvocation`; added `tasks/parallel/execute/{pending/get_call,pending/get_mat,call/build,call/out,call/run,call/mat_in,call/mat_out,call/mat}`, switched `.direct = mode.call != null` in `requests.zig` (`+28L`) and `[2]Receipt` ping-pong / nullable `MaterializeMode` in `evaluate.zig` (`+45L`), and updated `iteration_value/root.zig:50` & `module/execution/frame.zig:147`.
- **Verification & `--wave-gate` Proof of Work**:
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w203-stage1/bin/zxc-bootstrap`: `wall=6.45s max_rss=241MB bin=12.47MB STAGE1_SMOKE=PASS` (`infer 2161ms, emit 3024ms, write 255ms`).
    - `packages/compiler`: `zig build test test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2` passed (exit 0).
    - `packages/test`: `test-loop-string-copy`, `test-map-set`, `test-midend-opt`, `test-type-validation`, `test-module-generation`, `test-persistent-cache`, `test-native-declarations`, `test-ownership-contracts` all passed (exit 0, 5/5 persistent-cache).
    - `audit_wave.py`: `AUDIT=PASS POW=PASS`, `PROD_ZIG: +449 -1457 NET=-1008`, `DEL_FILES=6`, `MAX_SINGLE=+45 (evaluate.zig/context.zig)`, `SEED_NET=+0`, `EFF_RX_ZX=+627 (new_files=14, unref=0, micro_wrap=0)`, `ptrCast=-8`, `op_switch=+0`, `REPO_RULES=PASS`.

## 3. Next Wave Target (`genz` `SH2-A`/`SH2-B`/`SH2-C` remaining or `compiler/zx/modules/`)

- Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap"`.
- Notice `--wave-gate` requires **`PROD_ZIG_NET <= -1,000`** AND **`DELETED_PROD_ZIG >= 2`** (or `-1,800` for monolith single-file deletion), with **`MAX_SINGLE <= +50`** and zero `op_switch` increase. Strictly protect end-to-end `zray -> bin` cold/warm wall-clock time and peak RSS (`<= 255 MB / <= 7.0s` on `smoke_stage1.py`).
