# Wave 481: 单向拉取式生成器 `Cursor<T>` 试点落地（`G2-1`）

**结论**：3 路并行完成 ZX 表达式级 `yield`/`yield ...` 与 `Cursor<T>` 语法语义解析、通用结构化标签联合识别 `isStructuralUnion`、`analyzer/expressions/traversal/cursor/` 单模块私有无栈标签联合状态机降级、单所有权仿射校验，以及 14 组 `cursor_test` 运行时零分配/归并/zip/反例套件；`test-generators-cursor` 14/14 与 `test-generators` 27/27 全绿，`stage1` `bin=12.95MB`（守住 `<=13.00MB` 红线）、`smoke_stage1`、`compiler test`、`cli` 与 `--diagnosis-gate` 全过。

- **Self-Hosting / Perf**: `PROD_ZIG +4/-0`（`NET=+4`, `MAX_SINGLE=+2` `module_result.zig`/`ast.zig`, `SEED_NET=0`, `EFF_RX_ZX=+194`, `ptrCast=+0`, `entries.zig=+0`, `mutable_opaque=+0`, `zig:*=+0`）；`STAGE1_SMOKE=PASS`（`wall=10.57s`、`max_rss=331MB`、`bin=12.95MB`）
- **Verify**（增量 `stage1` + 受影响单测/E2E）：45 份新增/修改 `.zx`/`.rx` `zxc lint` 零报错；`compiler test` 全过；`test-generators-cursor`（14/14，含 `FailingAllocator` 零堆分配验证）与 `test-generators`（27/27）全过；`cli` 编译通过；`npm run test:rules` **49/49**；`REPO_RULES=PASS`；`AUDIT=PASS POW=EXEMPT(diagnosis)`

## 核心改动

- **语法、类型识别与线性所有权**：扩展 `ExprKind.{Yield,YieldAll}` 与 `FrameKind.{Yield,YieldAll}`（拒 `yield*`、`async`/`store`/公开导出与 `>1` 类型实参），抽取 `isStructuralUnion`（`core/type_table`）统一覆盖 `$WalkStep`/`$CursorStep`/`$Cursor#`，并在 `ownership/runtime` 对 `$Cursor#` 强制移动语义、禁用 `copy()`/双重 `.next()`/回调及异步捕获。
- **无栈标签联合状态机降级（`cursor/`）**：新增 `analyzer/expressions/traversal/cursor/`（`input_signature`/`initial`/`step`/`request`/`segment`/`liveness`/`layout`/`trampoline`/`arms`/`pack`/`target` 等），将私有 `Cursor<T>` 函数降级为 `$Cursor#<name>` 标签联合与 `$cursor_next#<name>` 迭代跃迁函数并重写活跃槽位局部符号（零新增 `TypeKind`/`ExpressionKind`、零源模板）。
- **测试与基线协同**：新增 `packages/test/tests/generators/cursor/cursor_test.zig`（8 组运行时等价与 `FailingAllocator` 零分配校验、bounded 消费/有序归并/zip 及 6 组反例矩阵，共 14 项测试）与 `test-generators-cursor` 构建步骤，并同步更新 `syntax_test.zig` 两条已废止 `{ $store }` 头参数负例期待值。
- **Diff**: `PROD_ZIG +4/-0`（仅 `core/src/ast.zig` `+2` 与 `module_result.zig` `+2` 枚举同步）、`EFF_RX_ZX +194`，零编译器自举侧 `Cursor`/`yield` 消费，零 `--serve` 或 worktree 残留。
