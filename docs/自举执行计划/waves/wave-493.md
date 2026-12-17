# Wave 493: 自举 `bindDefImport` 与被调 Store 授权并收敛表达式/应用状态（`-183L` Zig）

**结论**：将 [zx.zig](../../../packages/compiler/src/rx/analysis/project/mixed/zx.zig) 中的 `<State>` 成员导入匹配（`bindDefImportPub`）与被调 `<State>` 权限校验（`checkCalleeStores`）迁入 [resolve_def_import.zx](../../../packages/compiler/src/rx/analysis/state_hooks/listener_plan/resolve_def_import.zx) 与 [check_callee_stores.zx](../../../packages/compiler/src/rx/analysis/state_hooks/listener_plan/check_callee_stores.zx) 并接入 `RxListenerOp`，同步在 [expression.zig](../../../packages/compiler/src/rx/analysis/expression.zig) 与 [app_state.zig](../../../packages/compiler/src/rx/analysis/app_state.zig) / [project.zig](../../../packages/compiler/src/rx/analysis/project.zig) 收口重复门面错映、上下文解析与源码预处理，共净减 `183` 行生产 Zig。`zxc-bootstrap` 保持 `12.84 MB`，`AUDIT=PASS POW=PASS`。

- **Self-Hosting / Perf**: `PROD_ZIG +242/-425`（`NET=-183`, `DEL_FILES=0`, `MAX_SINGLE=-5` `<= 0`, `SEED_NET=0`, `EFF_RX_ZX +176`, `unref=0`）；`STAGE1_SMOKE=PASS`（`wall=10.71s`, `max_rss=333MB`, `bin=12.84MB` <= `13.00MB`）
- **Verify**（基于 `w485-stage3` 编 `w493-stage1`）：`compiler test`（`ReleaseSmall`, `1m17s`）全过；`packages/cli` 构建与单测（`ReleaseSmall`, `1m22s`）全过；`packages/test` `state-tests` **119/119**（含 3 项基准）、`test-rx-inference` / `test-rx-text` / `test-rx-cli`（CLI `11/11` + Store `16/16` + native `8/8` + disk `9/9` + watch `1/1` + S0–S5c E2E `33/33`）全部通过；`zxc lint packages/compiler/src` 0 错；`npm run test:rules` **49/49**；`REPO_RULES=PASS`；`AUDIT=PASS POW=PASS`

## 核心改动

- **`bindDefImport` 与 `checkCalleeStores` 自举（`rx/analysis/state_hooks/`、`project/mixed/zx.zig`）**：在 `RxListenerOp` 新增 `ResolveDefImport` 与 `CheckCalleeStores` 分支接管 `.state.zx` 导入成员匹配及调用点权限检查；在 `zx.zig` 改以 `comptime` 生成 `HookNameLists` 并复用 `Preparation.mapFacadeError`。
- **表达式门面与上下文解析收敛（`rx/analysis/expression.zig`）**：提取 `mapFacadeErr`、`runIndexedNode` 并统一 `Scope.selectWithExtra` / `Scope.resolveContexts`。
- **应用状态预处理复用（`rx/analysis/{app_state,project}.zig`）**：抽出 `AppState.prepareSource` 与 `AppState.dupeExports` 供 `AppStateResolver.resolve` 复用，收口 `isStatePath`、`castSlice` 与 `failFromDiagnostic`。
- **Diff**: `总 Zig 净删行 -183`（`+242/-425`：`zx.zig -91L`、`project.zig -57L`、`expression.zig -30L`、`app_state.zig -5L`），`单文件最大 Zig 净增 -5`，`seed Zig 净变 +0`；零 `--serve` 或 worktree 残留。
