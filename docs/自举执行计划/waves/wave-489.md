# Wave 489: 自举状态/效应探测 AST 修补与 `compileDispatch` IR 构造（`-159L` Zig）

**结论**：两条编译器自举轨道全部验证通过——（A）将 [local_states.zig](../../../packages/compiler/src/rx/analysis/project/mixed/local_states.zig)、[state_hooks.zig](../../../packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig) 与 [effect_hooks.zig](../../../packages/compiler/src/rx/analysis/project/mixed/effect_hooks.zig) 中重复的三类探测 AST 导入过滤/类型修补迁入 [patch_probe.zx](../../../packages/compiler/src/rx/analysis/state_hooks/ast_lower/patch_probe.zx) 并复用 `linkSyntheticProgramPub` 消除 `compileEntryContextWrapperFn` 手工链接胶水，净减 `-123L`；（B）将 [zx.zig](../../../packages/compiler/src/rx/analysis/project/mixed/zx.zig) `compileDispatch` 四分支（身份恒等、事务开始/提交、`emit` 空操作、Reducer 分发）手工 IR 构造迁入 [listener_simple_fn_ir.zx](../../../packages/compiler/src/rx/analysis/state_hooks/listener_simple_fn_ir.zx) 并复用 `RxListenerOp` 与 `linkSyntheticProgramPub`，净减 `-36L`。`zxc-bootstrap` 为 `12.86 MB`，`AUDIT=PASS POW=PASS`。

- **Self-Hosting / Perf**: `PROD_ZIG +183/-342`（`NET=-159`, `DEL_FILES=0`, `MAX_SINGLE=-17` `<= 0`, `SEED_NET=0`, `EFF_RX_ZX +252`, `unref=0`）；`STAGE1_SMOKE=PASS`（`wall=11.76s`, `max_rss=335MB`, `bin=12.86MB` <= `13.00MB`）
- **Verify**（基于 `w485-stage3` 编 `w489-stage1`）：`compiler test`（`ReleaseSmall`, `1m16s`）全过；`packages/cli` 构建与单测（`ReleaseSmall`, `1m29s`）全过；`packages/test` `state-tests` **119/119**（含 `s4a`/`s4b2`/`s5a` 基准）、`test-rx-inference` / `test-rx-text` / `test-rx-cli`（CLI `11/11` + Store `16/16` + native `8/8` + disk `9/9` + watch `1/1` + S0–S5c E2E `33/33`）全部通过；`zxc lint packages/compiler/src` 0 错；`npm run test:rules` **49/49**；`REPO_RULES=PASS`；`AUDIT=PASS POW=PASS`

## 核心改动

- **探测 AST 修补与入口包装复用（`state_hooks/ast_lower/patch_probe.zx`）**：统一接管 `Local` / `ApplyTxn` / `EffectsEnv` 三类探测体的导入裁剪与 `Output` 类型替换，删除 3 个 Zig 文件内重复的 AST 修补循环与手工 ownership 链接样板。
- **`compileDispatch` 合成函数 IR 自举（`state_hooks/listener_simple_fn_ir.zx`）**：在 `RxListenerOp` 增加 `BuildSimpleFnIr`（`ProviderIdentity` / `UnitNoop` / `ReducerDispatch`）并由 `zx.zig` `linkSimpleFn` 统一收口链接，消除 4 段手写 IR 构造与重复缓存包装。
- **Diff**: `总 Zig 净删行 -159`（`+183/-342`：`state_hooks.zig -65L`、`effect_hooks.zig -41L`、`zx.zig -36L`、`local_states.zig -17L`），`单文件最大 Zig 净增 -17`，`seed Zig 净变 +0`；零 `--serve` 或 worktree 残留。
