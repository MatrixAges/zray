# 独立待办计划：有限类型化错误抛出 `throw` 与新 `stage0` 晋升

> **对应任务**：[todos_self_hosted.md](../../todos_self_hosted.md) `T-throw`（语言能力补齐，解锁后续 `FS-1` `std:json` / `std:url` 等纯 ZX 标准库迁移）
> **安全约束**：晋升新 `stage0` 前，所有自举源码（`core`/`compiler`/`genz`/`lint`/`cli`）**严禁使用 `throw` 语法**；所有 `zig build` 与测试仅由主控串行执行。

## 模块拆分与互斥并发轨道

- [x] **T1**：`packages/core/src/error_effects`（`--owns packages/core/src/error_effects`）
    - 在 `block.zx` 处理 `StatementKind.Result` 时，若结果表达式类型为 `Kind.ErrorSet`，将该错误集合的全部成员名通过 `add` / `merge_names` 合并到函数推断错误效应集合 `state.names`，确保直接 `throw error.<Name>`、多分支收敛及 `try` 后 `throw err` 准确向上传播错误集。
- [x] **T2**：`packages/compiler/src/zx/frontend`（`--owns packages/compiler/src/zx/frontend`）
    - 确认 `Keyword.Throw` 词法识别，在 `parser/body/` 新增 `StatementKind.Throw`、`Phase.ThrowValue` 与 `grammar/throw.zx`（及 `statement.zx`、`result.zx`、`step.zx`、`value.zx`、`grammar/index.zx`、`syntax/native/statement.zx` 与前端 `StatementKind` 分发），解析 `throw error.<Name>` / `throw <expr>` 并拦截裸 `throw`。
- [x] **T3**：`packages/compiler/src/zx/{analysis,ir,ownership}` 与 `packages/compiler/src/rx/analysis/state_hooks`（`--owns packages/compiler/src/zx/analysis packages/compiler/src/zx/ir packages/compiler/src/zx/ownership packages/compiler/src/rx/analysis/state_hooks`）
    - 在 `analyzer/statements/traversal/` 新增 `Action.Throw`，支持 `throw error.<Name>`（构造单例 `Kind.ErrorSet` + `ExpressionKind.ErrorValue`）与 `throw <err>`（校验 `Kind.ErrorSet`），均降级为 `StatementKind.Result` 且允许用于 `void` 与非 `void` 函数。
    - 同步更新 `walk_block.zx`、禁用 `loop`/`walk`/`cursor` 块内 `throw`，同步 `rx/analysis/state_hooks` AST 遍历分支、放行 `zx/ir/canonical/scopes/statement.zx` 对 `Kind.ErrorSet` `Result` 的校验，并在 `zx/ownership` 中检查 `throw` 引用而不污染正常返回值借用所有权。
- [x] **T4**：`packages/genz/src/analysis`（`--owns packages/genz/src/analysis`）
    - 在 `statements/block/plan.zx`、`statements/emit/{result_source,result.rx,lower_result,model}`、`inline/plan.zx` 等路径识别 `Kind.ErrorSet` 返回：跳过尾绑定融合、线程结果打包、稀疏输出转换、状态所有权投影及事务提交/内联展开，直接生成纯 Zig `return error.<Name>;` / `return <err>;`。
- [x] **T5**：`packages/lint/src`（`--owns packages/lint/src`）
    - 审计 `lint/src` 中语句与关键字扫描/排版规则，确保 `throw error.Foo` / `throw err` 经 `zxc format` 与 `zxc lint` 幂等排版且无误报。
- [x] **T6**：`test-throw` 语言回归套件与 Tier 2 三阶段 `stage0` 晋升（`--owns packages/test/tests/language/statements/throw packages/test/build/throw_tests.zig packages/test/build.zig`）
    - 补齐正反例与 `allocation_testing` 零泄漏验证，仅跑改动相关套件（`compiler`、`cli`、`test-throw`、`test-rx-inference`、`test-state` 及相关 `try` 测试），完成三阶段不动点（`stage2 == stage3`）与冷冒烟，晋升新 `stage0` 并同步 `docs/zx_design_doc.md`。
