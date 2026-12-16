# Wave 486: `G2-5` 清洗并启用 G2 Lint 规则、`Cursor` 试点迁移与 §10 文档同步

**结论**：完成 `G2-5` 并正式收官整个 `G2` 方案——在 [cursor_fields.zx](../../../packages/lint/src/semantic/generator/cursor_fields.zx) 收紧对象游标步进判断（限定 `2..4` 字段且仅 `1` 个非忽略可空字段）彻底消除多可空配置初始化对象误报，于 [collect.zx](../../../packages/lint/src/semantic/generator/collect.zx)、[cursor_step.zx](../../../packages/lint/src/semantic/generator/cursor_step.zx) 与 [incremental_machine.zx](../../../packages/lint/src/semantic/generator/incremental_machine.zx) 在常规 `zxc lint` 中正式启用 `[prefer-cursor-step]` 与 `[prefer-cursor-machine]`；完成 [prepare_argv.zx](../../../packages/cli/src/arguments/prepare_argv.zx) `Cursor<string>` 试点迁移（零额外堆分配冲突、`35/35` CLI 全绿、`zxc-bootstrap` 体积与耗时零回退）；同步更新 §10 五份文档并全部勾选 `[x] G2-1..5`。

- **Self-Hosting / Perf**: `PROD_ZIG +0/-0`（`NET=0`, `SEED_NET=0`, `EFF_RX_ZX +102`, `ptrCast=+0`, `mutable_opaque=+0`, `zig:*=+0`）；`STAGE1_SMOKE=PASS`（`wall=10.93s`、`max_rss=336MB`、`bin=12.89MB` / `13,514,368 B` 与 `stage0` 完全持平）
- **Verify**（基于 `w485-stage3`）：全量变更 `.zx` `zxc lint` 0 错；`packages/cli` 构建（`19337104 B`）与单测 **35/35**；`test-generators` **29/29**（含 `census_test` 配置对象负例与 `lint_test` G2 启用正反例）；`test-generators-cursor` **41/41**；`npm run test:rules` **49/49**；`REPO_RULES=PASS`；`AUDIT=PASS POW=EXEMPT(diagnosis)`

## 核心改动

- **G2 Lint 误报清洗与常规启用（`packages/lint/src/semantic/generator/`、`packages/test/tests/generators/`）**：在 `cursor_fields.zx` 约束 `hasYieldOptional` 仅接受 `count in 2..4 && opt_count == 1`，移除 `collect.zx` `include_g2` 门控并对齐 `[prefer-cursor-step]` / `[prefer-cursor-machine]` 常规诊断提示，于 `census_test.zig` 与 `lint_test.zig` 补齐正反例验收。
- **纯 ZX `Cursor<string>` 试点（[prepare_argv.zx](../../../packages/cli/src/arguments/prepare_argv.zx)）**：以私有 `expandStyleArgs(args: string[]): Cursor<string>` + `yield` 替代 `{ index, seen_positional, tail_mode, out }` 手写状态循环并在入口以 `.next()` 消费，保持既有全部参数规范化语义与 `35/35` 测试全绿。
- **§10 语言与约定文档同步（`docs/zx_design_doc.md`、`docs/zx_generators_plan.md`、`rules/{代码规范,RX开发约定}.md`、`packages/skills/rx/编码约定.md`）**：补齐 `Cursor<T>`/`Cursor<Y, R>`/`Cursor<Y, R, N>`、`CursorStep<Y, R>`、`yield ...sub(args)`、RX `<Loop>`+`<Switch>` 驱动、7 条 `warning[generator]` 规则与内部/用户文档分工边界；[todos_self_hosted.md](../../todos_self_hosted.md) 勾选 `[x] G2-1..5`。
- **Diff**: 5 份规范与技能文档、6 份 `lint`/试点 `.zx`、2 份测试 `.zig` 与本波归档文档，零 Zig 核心源码改动，零 `--serve` 或 worktree 残留。
