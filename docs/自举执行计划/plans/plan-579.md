# Plan 579: `EX-1` + `EX-2` ZX `const expression` 列表语法、AST 标记、格式化支持与三阶段 `stage0` 晋升

> 模式：`--wave-gate`（纯前端语法糖、AST 标记与格式化排版，零新 IR 节点、零运行时开销、不改动 `genz`；**自举源码严禁提前使用新语法**，经冷态三阶段 `ReleaseSmall` 不动点晋升 `w579-stage3` 解锁 `EX-3`）  
> 基线：`99d051d97`，pinned `stage0`：`.zig-cache/verification-tmp/w578-stage3/bin/zxc-bootstrap`（`14.27 MB`，SHA-256 `235c8a45067f649f953cd0adf68484184a6477c27f1842f94b593e19e3698a47`）  
> 方案依据：[docs/zx_expression_list_and_match_lint_plan.md](../../zx_expression_list_and_match_lint_plan.md) Part A（§1.1–§1.4、`EX-1`、`EX-2`）。

## 共享辅助与唯一归属清单（`AR-31`）

| 归属目录 / 文件集合                                                                                                                                                                                                                                                                                                                                        | 唯一归属轨道                                 | 职责边界                                                                                                                                                                                                                                                                  |
| :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `packages/core/src/ast.zig`, `packages/compiler/src/zx/frontend/{parse,module_result}.zig`, `parser/expressions/{prepare,state,grammar/condition,grammar/binary.zx,grammar/simple_return.zx}`, `syntax/program/order/syntax_marks.zx`, `rx/analysis/expression/fast_path`, `rx/analysis/state_hooks/ast_lower`, `zx/analysis/expression_program/syntax.zx` | **Track 579A (`EX-1` 编译器与格式化标记)**   | 扩展 `Connector` + `ConnectorFamily`，拆除非逻辑首项 `!!` 包装实现左结合算术/回绕饱和/位运算/空合并列表与跨家族拒收；新增 `ExprNode.expression_list: bool`（与 `condition_list` 隔离避免误套 30 列条件限制）并在 `syntax_marks.zx` 发射 `Kind.Condition` 复用竖向对齐排版 |
| `packages/compiler/tests/style/format_test.zig`, `packages/test/tests/ergonomics/expression_list_test.zig`, `packages/test/build.zig`                                                                                                                                                                                                                      | **Track 579B (`EX-1` 语义/运行/格式化测试)** | 补齐语法、左结合与项内优先级运行时求值（算术/回绕饱和/位运算/空合并）、跨家族混用拒收、符号别名拒收、类型错误与 `zxc format` 竖向排版及幂等性回归测试                                                                                                                     |

## 严格互斥并发轨道与待办清单

### Track 579A (`EX-1`)：解析器、AST `expression_list` 标记与排版标记接入

- **OWNS**: `packages/core/src/ast.zig`, `packages/compiler/src/zx/frontend/parse.zig`, `packages/compiler/src/zx/frontend/module_result.zig`, `packages/compiler/src/zx/frontend/parser/expressions/prepare`, `packages/compiler/src/zx/frontend/parser/expressions/state`, `packages/compiler/src/zx/frontend/parser/expressions/grammar/condition`, `packages/compiler/src/zx/frontend/parser/expressions/grammar/binary.zx`, `packages/compiler/src/zx/frontend/parser/expressions/grammar/simple_return.zx`, `packages/compiler/src/zx/frontend/syntax/program/order/syntax_marks.zx`, `packages/compiler/src/rx/analysis/expression/fast_path`, `packages/compiler/src/rx/analysis/state_hooks/ast_lower`, `packages/compiler/src/zx/analysis/expression_program/syntax.zx`
- [x] 在 `prepare/model.zx`（与 `prepare/index.zx`）扩展 `Connector`（`Add`/`Sub`/`Mul`/`Div`/`Rem`/`WrapAdd`/`WrapSub`/`WrapMul`/`SatSub`/`BitAnd`/`BitOr`/`BitXor`/`Shl`/`Shr`/`Coalesce`）及 `ConnectorFamily`（`Logical`/`Arithmetic`/`Bitwise`/`Coalesce`）
- [x] 改造 `grammar/condition/{start,const,connector,fold,fold_coalesce,resume}.zx`：识别新小写词原语（不设符号别名）、推迟首项 `!!` 包装至确定为逻辑族（保留单条 `( - x )` 兼容与现有逻辑族 100% 等价语义）、对算术/位运算族左结合发射标准 `ExprKind.Binary` 并标记 `expression_list: true`、对 `coalesce` 族复用 `control.scratch` LIFO 栈右结合折叠 `a ?? (b ?? c)` 以匹配 ZX `T? ?? T -> T` 类型规则且保持自上而下短路求值，严禁跨家族混用
- [x] 在 `ExprNode`（ZX `state/{model,node}.zx`、Zig `ast.zig`/`parse.zig`/`module_result.zig` 及全部直接构造点）增加 `expression_list: bool`，在 `syntax_marks.zx` 对 `item.condition_list || item.expression_list` 发射 `Kind.Condition` 接通 `packages/lint/src/layout/` 竖向排版

### Track 579B (`EX-1`)：语法、运行时求值与格式化幂等测试套件

- **OWNS**: `packages/compiler/tests/style/format_test.zig`, `packages/test/tests/ergonomics/expression_list_test.zig`, `packages/test/build.zig`
- [x] 新增 `packages/test/tests/ergonomics/expression_list_test.zig` 并接入 `packages/test/build.zig`（`test-expression-list` 挂入 `test_step`）：覆盖全部 15 个新增连接原语的编译与 Zig 运行时左结合求值、项内优先级、与 `const condition` 并存、跨家族混用拒收、符号别名（`- +`/`- &`/`- ??`）拒收、类型不匹配诊断与格式化幂等
- [x] 在 `packages/compiler/tests/style/format_test.zig` 补充 `const expression` 列表竖向对齐、缩进与幂等格式化测试

## 主控串行验收清单（`EX-1` + `EX-2`）

- [x] 用 `w578-stage3` 编 `w579-stage1`，运行 `packages/compiler` 单测、`packages/cli` 构建与单测、`test-expression-list`、`test-shortcut-lint`、`test-zx-import-order`、`test-dx123` 全绿
- [x] `EX-2`：清 `bootstrap-functions` 缓存执行冷态三阶段 `ReleaseSmall` 不动点（`w579-stage1 -> w579-stage2 -> w579-stage3`，确认 `stage2 == stage3` 逐字节一致），3× 空闲隔离 `smoke_stage1.py --bin w579-stage3` 验证零 RSS/耗时回退，晋升 `w579-stage3`
- [x] 运行 `doc_examples_drift_test.ts`、`pnpm run test:rules`、`pnpm run format:check`、`check_repo_rules.py --report-unreferenced-bin "$S3"` 与 `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin "$S3"` 全绿，勾选 `[x] EX-1`、`[x] EX-2` 并提交推送
