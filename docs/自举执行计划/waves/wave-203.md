# Wave 203：`SH2-B` / `SH2-C` `LowerParallel` 全量吸收语句遍历、`Transform`、`Scope`、迭代字面量、任务启动与调用执行（退役 6 份 Zig 与 10 项 Facade 操作）

> 基线：`06bafe093` · 固定 `stage0`：**`.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap`**（`12.00 MB`，SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`）· 零新增四类越界、零 `RawCode`、`@ptrCast` 净减 8 处、`op_switch` 净变 `+0`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波核心改动

1. **Pilot 切片（语句遍历 & `Transform` 执行入湖 `LowerParallel`）**：
    - 物理 `git rm` [zx/statements/traversal/host.zig](../../../packages/genz/src/zx/statements/traversal/host.zig)（`-205L`）与 [zx/transform/execution.zig](../../../packages/genz/src/zx/transform/execution.zig)（`-235L`），从 `analysis/facade/{execution.rx, execution_model.zx, execution_response.zx, exec_tagged/request_op.zx}` 退役 `DirectAstRange`、`MembersGet`、`ExecuteStatementTraversal`、`ExecuteTransform`（删除对应 8 份 `unwrap`/`wrap` 文件）；
    - 打通 [functions/body/execute/statements/request.zx](../../../packages/genz/src/analysis/functions/body/execute/statements/request.zx) `WalkPause.Binding` 符号表同步与 [functions/body.zig](../../../packages/genz/src/zx/functions/body.zig) `outcome.prepare` / `effects` 顺序，新增 [growth.zig](../../../packages/genz/src/zx/growth.zig)（`+38L`）与 [members.zig](../../../packages/genz/src/zx/members.zig)（`+27L`）。
2. **`Scope`、作用域复用与非迭代局部块吸收**：
    - 物理 `git rm` [zx/scope.zig](../../../packages/genz/src/zx/scope.zig)（`-217L`）、[zx/scope/reuse.zig](../../../packages/genz/src/zx/scope/reuse.zig)（`-96L`）与 [zx/value_call/locals.zig](../../../packages/genz/src/zx/value_call/locals.zig)（`-119L`），退役 `LowerScopeBindings` 与 `ValueBlockRegister`（删除对应 2 份 `unwrap`/`wrap` 文件）；
    - 在 `tasks/parallel/execute/scope/`（`start.zx`/`resume.zx`/`dispatch.zx`/`run.rx`）接管 `.ValueScope`/`.BufferedScope` 与 `expressions.extra` `Scope` 行解码，配合 [scope/bindings/run.rx](../../../packages/genz/src/analysis/scope/bindings/run.rx) 合流 `value/locals/block.rx`，新增 `ScopeGuard`（[context.zig](../../../packages/genz/src/zx/functions/context.zig) `+45L`）与 `toggleMutable`/`restoreScope`（[scope.zig](../../../packages/genz/src/zx/functions/scope.zig) `+38L`），清理 `lower.zig`（`-9L`）与 `binding/scope/` 冗余符号回传。
3. **迭代字面量、`lowerOperands`、`LowerIterationCall` 与 `ExecuteTaskStart` 吸收**：
    - 在 `expressions/evaluate/` 新增 `lit_next.zx`/`lit_out.zx`/`lit_step.rx`/`lit_run.rx`/`lit_eval.rx` 并更新 [buffered.rx](../../../packages/genz/src/analysis/expressions/evaluate/buffered.rx)，结合 `tasks/parallel/execute/{task_in.zx,task_out.zx,task_run.rx}` 退役 `IterationLiterals`、`LowerIterationCall` 与 `ExecuteTaskStart`（删除对应 6 份 `unwrap`/`wrap` 文件）；
    - 精简 [iteration_value/root.zig](../../../packages/genz/src/zx/iteration_value/root.zig)（`-38L` 净变，删除 `Literals`）与 [expression_map.zig](../../../packages/genz/src/zx/expression_map.zig)（`-36L`，删除 `lowerOperands`）。
4. **调用执行与借用参数物化并入 `LowerParallel` 并清退 `zx/invocation/execute.zig`**：
    - 物理 `git rm` [zx/invocation/execute.zig](../../../packages/genz/src/zx/invocation/execute.zig)（`-295L`），从 `analysis/facade/*` 退役 `LowerInvocation`（删除 `unwrap_lower_invocation.zx`、`wrap_lower_invocation.zx`）；
    - 在 `tasks/parallel/execute/` 新增 `pending/{get_call,get_mat}.zx` 与 `call/{build.zx,out.zx,run.rx,mat_in.zx,mat_out.zx,mat.rx}`，由 [tasks/parallel/execute/run.rx](../../../packages/genz/src/analysis/tasks/parallel/execute/run.rx) 统一承接 `.Call`/`.ValueCall`、`direct` 调用（`callValue` / `pointerInvocation` / `.Local` / `.BindCall`）与 `.Auto`/`.Object` 物化；
    - 在 [expressions/evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig)（`+45L` 净变）保留 `[2]Receipt` 乒乓槽位与 `mode.call != null` `.direct` 路由，在 [expressions/requests.zig](../../../packages/genz/src/zx/expressions/requests.zig)（`+28L` 净变）实现 `callInput` 与 `resolveBorrowed`，并更新 [iteration_value/root.zig](../../../packages/genz/src/zx/iteration_value/root.zig) 与 [module/execution/frame.zig](../../../packages/genz/src/zx/module/execution/frame.zig)。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=18`
- **总 Zig 净删行**：`PROD_ZIG: +449 -1457 NET=-1008`（`RATIO=0.3082`、`DEL_FILES=6`：`invocation/execute.zig`、`scope.zig`、`scope/reuse.zig`、`statements/traversal/host.zig`、`transform/execution.zig`、`value_call/locals.zig`）
- **单文件最大 Zig 净增**：`+45 (packages/genz/src/zx/expressions/evaluate.zig / packages/genz/src/zx/functions/context.zig)`（严格 `<= 50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +627 (eff +940/-313, raw +1401/-804 net +597, new_files=14, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=-8(+4/-12)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0(+0/-0)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1，均在终版源码后执行通过）

1. **`w203-stage1` 增量引导构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w203-stage1/bin/zxc-bootstrap`：**`wall=6.45s max_rss=241MB bin=12.47MB STAGE1_SMOKE=PASS`**（`infer 2161ms, emit 3024ms, write 255ms`，显著优于 `<= 12s / <= 1200MB / <= 13MB` 红线与 `<= 7.0s / <= 255MB` 目标；验毕清理 `w203-*` 临时产物）。
2. **源码格式、lint 与 Zig 检查**：
    - `./packages/cli/zig-out/bin/zxc fmt --write` 与 `zxc lint --max-lines 600` 覆盖所有修改/新增 `.rx`/`.zx` 文件通过；
    - `zig ast-check` 覆盖修改 `.zig` 文件，`git diff --check` 通过。
3. **编译器与端到端测试**：
    - `packages/compiler`：`zig build test test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`（exit 0）；
    - `packages/test`：`zig build test-loop-string-copy test-map-set test-midend-opt test-type-validation test-module-generation test-persistent-cache test-native-declarations test-ownership-contracts -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`（exit 0，5/5 persistent-cache 全绿）。
4. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve --verbose`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
