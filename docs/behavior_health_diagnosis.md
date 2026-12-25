# 行为健康诊断

- **最新更新时间**：`2026-12-25 09:06`
- **当前状态**：**需纠偏（性能与体积成果显著，但在途验证出现并发 OOM/连续超时浪费约 40 分钟、重复 3 轮三阶段自编译，且深挖发现 `CZ-2` 数值运算跨位宽去 `@as` 语义缺陷与多处测试盲区；新增 `DX-55` 与 `DX-56` 已写入 `docs/todos_self_hosted.md`）**。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 实证亮点（保持成果）

- `w610`（`62ca4ce8f`）已顺利收口：`smoke_stage1.py` 3× 空载 **`10.41s / 269.3 MB`**。
- 在途 `w611`（修 `f32` 后）`stage2 == stage3` 逐字节一致（`17,532,256 B / 16.72 MB`），3× 空载 **`10.40/10.44/10.45s`（avg `10.43s`）、`271/269/265 MB`（avg `268.3 MB`，新低）**，`bad_defs=0`；`main/part_{0..3}/functions.zig` **`28.84 -> 25.12 MB`（`-12.9%`）**、`block_N:` **`91,896 -> 45,707`（`-50.3%`）**、`@as(` **`67,396 -> 53,155`（`-21.1%`）**，单分区 `types/` **`9.97 -> 2.24 MB`（`-77.5%`）**。

## 2. 实证异常与纠偏指令（立刻执行）

1. **先修 `CZ-2` 数值运算跨位宽去 `@as` 缺陷（`DX-55`，提交前必处理）**：
    - `packages/genz/src/printer/expression/compact_binary.zx:36-41` 将算术/位运算（`p == 40/60/70` 且非 `??`）置入 `flags = comparison`，配合 `packages/genz/src/printer/simplify/elide_as.zx:64-65,153-196` 的 `concrete(...)` 仅判 AST 节点形态而**不知对侧真实位宽**；遇到 `u8 + @as(u32, 1000)` 或 `u8 + @as(u32, 1)` 会把右侧降为 `comptime_int`，触发溢出编译错误或静默缩窄结果类型（同理之前已踩 `f32 -> f64` 错剥）。
    - **指令**：无精确类型表时立即将算术/位运算移出 `comparison` 去 `@as` 范围（仅保留确知同类型目标或下沉至 lower 阶段按真实类型判定），补 `u8 + @as(u32, 1000)` / `u8 + @as(u32, 1)` 回归单测。
2. **禁止再提交大杂烩 `packages/test` 批次（止损 OOM 与超时）**：
    - 实证 08:20–09:05 连续 5 次大批量命令触发 **`OOM_GUARD`（`8986.1 MB > 8192 MB`）** 与 **4 次 124 超时**（浪费约 40 分钟），原因包括 `test-standard-resources` 内部并行拉起多个 `zig build` 叠加 20 个目标同跑。
    - **指令**：今后按 2–4 个轻量目标分组执行，`test-standard-resources` 单独运行；迭代期只重编 `stage1`，仅在修完缺陷准备最终提交时跑 **1 次** `stage2 -> stage3`（本轮已重编 3 轮，修完 `DX-55` 后合并最终验收一次性收口，不要再拆零碎重编）。
3. **查清全部 4 处失败测试根因再提交（`DX-56`，严禁放宽或绕过断言）**：
    - `bt16_runtime_opt_test.zig:356`（`"@Vector(16, u8)"`）、`literals_patterns_test.zig:349`（`"@as([]const u8, \"GET \")"`）、`integer_widening_test.zig:162`（`"@as(u16,"`）受 `CZ-5` 默认 `compact` 去掉 `, ` 空格与 `CZ-2` 去 `@as` 影响——应显式切 `Readable`（`compact = false`）或改为 AST/运行时语义断言，同时核实 `bt16` 第 2、3 项失败是否同因；
    - **`literals_patterns_test.zig:1194`（`negative diagnostics for top-level constant arrays`）单独核实失败原因**，确认非排版所致真实回归；
    - `s4b1_map_set_test.zig:906` 因 `const mut = ...` 与 `mut` 关键字冲突报错（存量测试盲区），顺手改名并在 `verify_tier1.py` 分批补齐覆盖。
