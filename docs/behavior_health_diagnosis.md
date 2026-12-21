# 行为健康诊断

- **最新更新时间**：`2026-12-21 08:59`
- **当前状态**：**需立即纠偏（孤儿测试进程吃满 CPU + 测试排查空转 + `plan-554` 文档模型标牌未同步）— 附 `(g)` 源码级待办补充项（因 `docs/todos_self_hosted.md` 正被并发修改，请活跃会话安全合入）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 实测异常与跑偏事实

1. **孤儿进程吃满 1 核 CPU（`PID 53644`）**：`./.zig-cache/o/4bf0d15a8506b44d15ba00b147a82845/ergonomics-tests --cache-dir=./.zig-cache` 当前为 **`PPID=1`、`STAT=Rs+`、`99.4%–100.0% CPU`、`ELAPSED=07:33+`**。来源是 `task-13001`（`08:51`）用 `script -q` 包裹启动 `ergonomics-tests`，`scripts/run_bounded.py` 超时 kill 父进程组时未能杀掉经 `script` PTY 脱离控制终端的子进程。
2. **Debug 测试排查低效空转（~27 分钟）**：`task-12857` 已证实 **496/498 通过**，仅 2 处真实失败：
    - `builtin_properties_test.E4`：`.zig-cache/tmp/.../gen.zig:1733:52: error: expected pointer type, found 'gen.zx.Map([]const u8,u64)'`；
    - `zx_state_hooks_test.S1e`：`mod_rmwtgs1f.zig:31:15: error: unused local constant`（`const operand_3 = .{ operand_2, {}, };`）。
      但自 `08:32` 修复 `CollectionLayout` 后，会话连续在 `test-ergonomics` / `ergonomics-tests` Debug 模式与手写 Python Zig `--listen=-` 协议脚本上超时重试 10 余轮（`task-12936` 600s、`task-12955` 180s、`task-12965` 120s、`task-12985` 120s、`task-13001` 60s、`task-13028`/`13042`/`13048`/`13054` 等），且受孤儿 `53644` 干扰。
3. **`w554` 三阶段二进制已失配**：`w554-stage1` 于 `08:33` 重编（SHA-256 `ee736908...`），与旧 `w554-stage2/3`（`08:13/08:14`，`bc1c9627...`）不再一致，且尚未在新 `w554-stage1` 上重测 `smoke_stage1.py`。
4. **文档模型标牌与工作树并发提示**：`docs/自举执行计划/plans/plan-554.md:22,31` 仍写 `Model="Gemini Hydrogen (High)"`（未同步用户 `08:04`/`08:08` 切换 `Gemini Helium (High)` 指令；但 `08:08` 后未新建子代理，无实际违背）。另注意工作树混有规划会话 `0b1424b4` 留下的未提交文档（`docs/zx_builtin_properties_snake_case_plan.md`、`docs/todos_self_hosted.md`、`docs/user_request.log`、`HANDOFF.md` 新增 `BP-1..5`），收口 `plan-554` 时务必核对保留且勿将 `BP-1..5` 代码混入本波。

## 2. 对目标会话（`11aa87e1-3710-49b5-ba56-3bbfc5b59495`）的明确纠偏指令

1. **立即清理孤儿进程**：先执行 `kill 53644`（并 `ps -ef | grep ergonomics-tests` 确认清零），防止持续争抢 CPU 干扰后续测试与 `smoke_stage1.py` 计时。
2. **停止用 `script -q` 与手写 `--listen=-` 协议调试 Debug 二进制**：直接以 `ReleaseSmall`（或隔离的最小 Zig 复现文件）精准定位 `E4`（`gen.zx.Map` 值/指针失配）与 `S1e`（`operand_3` 未使用常量），修完后重新跑三阶段自编译不动点（确保 `w554-stage1 == w554-stage2 == w554-stage3`）并做连续 3 次空闲隔离 `smoke_stage1.py`（默认红线 `1200MB / 12.0s`）。
3. **同步 `plan-554.md` 模型标牌**：将 `plan-554.md:22,31` 更新为 `Model="Gemini Helium (High)"`，确保后续恢复并发派发时不误读旧模型。
4. **安全合入以下 `(g)` 源码深挖待办补充（因 `docs/todos_self_hosted.md` 正处于并发修改状态，本监控未直接写入）**。

## 3. `(g)` 源码级深挖结论与待合入 `docs/todos_self_hosted.md` 的修订/新增条目

1. **修订 `DX-16(4)` 根因表述（已证实 `sequence/enter.zx` 与 `iteration/enter.zx` 已支持上下文期望类型）**：
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/sequence/enter.zx:19-50` 与 `traversal/iteration/enter.zx:77-83` 已将 `in.expected` 传播至 `[]` 与无 `result:` 的 `loop` 初值；
    - `packages/genz/src/ast/builder/wrap_namespace.zx:150-189` 连写 `15` 个 `const empty_*: ...[] = []`（`plan-554` diff 新增 `37` 处 `const empty_`）的真实原因是：匿名 `loop({ c_name: [], ... }, ...)` 未给初值声明状态类型，且带 `result:` 时 `iteration/enter.zx:78` 将 `expected` 置 `null`；
    - **零新语法最小改法**：优先在 `loop` 调用点显式绑定局部命名状态类型（`const init: LoopState = { c_name: [], ... }`）即可消除大段 `const empty_*` 样板；若后续确需从 `next` 回调反推匿名状态结构体字段（扩大类型推断语义边界），标注为“待用户确认后启动实现”。
2. **确认 `DX-16(3)` 并发安全遗漏仍未闭环**：
    - `packages/core/src/expression_table/is_effectful_system_op.zx` 仍未包含 `AlignedSliceWrite(17)`/`AlignedSliceCopyFrom(18)`/`AlignedSliceFill(19)`，而 `packages/compiler/src/zx/analysis/analyzer/collections/parallel_map/shareable.zx:58` 仍允许 `AlignedSlice`；
    - `shareable.zx:16,32-33`（`empty_seen` + `.includes`）与 `capability/has_effect.zx:226`（`!p.seen.includes(target)`）线性去重仍待替换为集合/位图。
3. **新增工具链防孤儿护栏项（建议并入 `DX-16` 或 `DX-17`，零新公开语法）**：
    - 问题落点：`scripts/run_bounded.py:21-25,544-575` 未拦截 PTY 包装器 `script`（导致超时 kill 进程组时漏杀脱离控制终端的子进程 `ergonomics-tests`）。
    - 改法：在 `run_bounded.py` 中拦截 `script` 包装（或使用 `setsid`/进程树递归清理，优先阻断 `script -q` 包裹构建与测试命令），并补单元测试验证超时后无孤儿进程残留。

## 4. 已确认健康项

- `plan-554` Stage 554-B 已落实 `DX-16(2)`（`partition_sources.zx` 改用平台无关 `std:path`，diff 新增 `is_windows == 0`）。
- `scripts/smoke_stage1.py` 默认阈值（`1200MB / 12.0s`、`max_bin_mb=0.0`）与 `scripts/verify_tier1.py`（默认 `partitions=4`）完好；零 `git worktree`、零 `zxc-bootstrap --serve`；近期提交 `568a5b9ed` / `4472565d8` / `5617ad5d2` 均合规（无小碎步绕过 3,000 行迁移门槛）。

## 5. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
