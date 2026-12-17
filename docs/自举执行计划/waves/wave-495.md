# Wave 495: ZX 有限类型化 `throw` 语句与 Tier 2 `stage0` 晋升

**结论**：对照 [plan-495.md](../plans/plan-495.md) 并发完成 `T1`–`T6` 全链路实现：零成本支持 `throw error.<Name>` 与 `throw <err>`（复用 `StatementKind.Result` + `Kind.ErrorSet` 零新增 IR 枚举）、补齐 `test-throw` 回归套件并完成三阶段自编译字节不动点（`stage1 == stage2 == stage3` SHA-256 `58c47b60...2361db5ba`），正式晋升 `w495-stage3`（`12.92 MB`、`11.34s`、`339 MB`）为新 `stage0`，彻底解锁 `FS-1` 纯 ZX 标准库迁移。

- **Plan & Metrics**: [plan-495.md](../plans/plan-495.md) · `GATE=diagnosis (AUDIT=PASS)` · `STAGE1_SMOKE=PASS`（`wall=11.34s`, `max_rss=339MB`, `bin=12.92MB` / `13,547,536 B`）· `FixedPoint SHA-256=58c47b60b63d7e277981917969d950008e95de885d21d659f6110ca2361db5ba`

## 工作量证明与按模块验证

- **错误效应与前端解析（`T1`–`T2`）**：`core/error_effects/block.zx` 识别 `Kind.ErrorSet` 结果并合并错误成员名；`zx/frontend/parser` 新增 `StatementKind.Throw`、`Phase.ThrowValue` 与 `grammar/throw.zx`，解析 `throw error.<Name>` / `throw <expr>` 并拒绝裸 `throw`（同步更新 `compiler/tests/language/negative_parse_test.zig`）。
- **语义、IR、所有权与钩子遍历（`T3`）**：`zx/analysis/analyzer` 通过 `raise_error.zx` / `Action.Throw` 将 `throw error.<Name>` 与判空后的 `throw <err>`（含 `void` 函数）降级为 `StatementKind.Result`，禁用 `loop`/`walk`/`cursor` 内 `throw`；`zx/ir/canonical` 放行错误集结果；`zx/ownership` 校验引用而不覆盖正常返回值借用所有权；`rx/analysis/state_hooks` 同步遍历分支。
- **代码生成与 Lint/文档（`T4`–`T5`）**：`genz/src/analysis`（`inline/plan.zx`、`statements/{block/plan,emit/{result,result_source,lower_result}}`）跳过尾绑定融合、输出包装、线程封装、事务提交与内联，直接发射 `return error.<Name>;`；`lint/src` 全过零报错；`docs/zx_design_doc.md` §9/§14.4 与 `todos_self_hosted.md` 已同步。
- **按模块定向验证与三阶段不动点（`T6` + Tier 2）**：`compiler` `zig build test` **386/386**、`cli` `zig build test` + `zig build` 全过、`packages/test` `test-throw`（**29/29 steps**，含值/void/跨模块/`try` 捕获再抛/零拷贝借用/`allocation_testing`/反例）、`test-rx-inference` 与 `test-state` **119/119** 全绿（`test-typed-try` **385/386**，仅既有 `typed-try-nested` 假定旧堆分配元组的独立用例未通过）；三阶段自编译 `stage1 == stage2 == stage3`、`smoke_stage1.py` 通过、`REPO_RULES=PASS`、`npm run test:rules` **49/49**。
