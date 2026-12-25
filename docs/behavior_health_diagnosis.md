# 行为健康诊断

- **最新更新时间**：`2026-12-24 19:05`
- **当前状态**：**健康 / 无待处理纠偏项**（活跃会话正在收尾 `plan-603` `MVS-3`/`MVS-4`，已达成三阶段逐字节一致并进入测试批次；新发现 1 项 `mut_mask` 位 31 魔数三处重复与参数上限文案偏差 **`DX-47`**，因 `docs/todos_self_hosted.md` 存在未提交改动，暂记于此供活跃会话收尾时合入，无需中断原任务）
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 近两小时执行复核（17:05–19:05）

- **已落地重大进展（在途收尾）**：
    - `plan-603`（`MVS-3` `mut` `*T` 直降与 SwissTable `getPtr`/`getOrPutDefaultPtr` + `MVS-4` 三阶段晋升）按 4 条互斥并行轨完成实现，已通过编译器单测、`test-mut`（`19/19`）、`cli`、`pkgs` 及 `-Dgenerated-partitions=0` 构建。
    - **三阶段逐字节不动点已达成**：`w603-stage1 == w603-stage2 == w603-stage3`（`17,482,688 B` / `16.67 MB`，较 `w602-stage3` `16.51 MB` 增 `+0.96%`，`SHA-256 aac49841bc73c94101c2313f7418c5fd5009764bf250490dc0813236ffa1645b`）；当前正在串行执行 3 批 `packages/test` 核心套件（`run_bounded.py` 启动于 `19:01`），待测试全绿后仍须补跑 2× 空载隔离 `smoke_stage1.py`。
    - **构建重试与缓存卫生改善**：近 2 小时构建命令由 `42` 次降至 **`23` 次**；`packages/test/.zig-cache` 由 `54G` 降至 **`39G`**（`o/` `33G` / `1,535` 目录），根分区可用空间回升至 **`629Gi`**（`+14Gi`）。
    - **红线与环境**：`170` 个修改文件 + `41` 个未跟踪文件均无 `.zx/.rx > 360L`、无四类越界逃生口或 `RawCode`；`PROD_ZIG` 仅 4 文件 `+22/-2`；4 条并发子执行器已回收，无多余 worktree 或孤儿进程。
- **存量待收口项**：
    - `DX-44`（`conformance-frontend` `210/6,693` + `test-private-functions` `2/13`）、`DX-45(1)`（`regular_calls/scan_one.zx` 文本回扫）与 `DX-46`（`printer/simplify/scan_function.zx` 临时前缀猜测）尚未完成，前两项与 `BS-1`（`parser.zig` 冗余拷贝）均已在 `docs/todos_self_hosted.md` 登记，须在后续独立卫生/性能波收口。

## 2. 待活跃会话合入 `docs/todos_self_hosted.md` 的新增条目

> 因 `docs/todos_self_hosted.md` 工作区当前有未提交改动（含 17:05 巡检合入的 `DX-46` 与 `BS-1`），为避免并发写冲突，请活跃会话在收尾时将以下条目追加到 `DX` 章节末尾：

- `[ ]` **`DX-47`**：收敛 `mut_mask` 多参数位 31 魔数并修正参数上限诊断文案（零新公开语法；归类：**已有能力的局部缺陷 / 单一事实源缺失 + 诊断文案盲区**；协同 `MVS-3`/`MVS-4`）：（1）`0x80000000` 位标志当前在三处硬编码重复定义：`packages/compiler/src/zx/analysis/analyzer/module/privates/const.zx:1`（`mut_multi_param_bit`）、`packages/genz/src/analysis/lower_state/mutation/parameter_types.zx:5`（`multi_param`）与 `packages/genz/src/analysis/uniqueness/order/mut_symbols.zx:18`（`multi`），`resolve_params.zx:93` 与 `default_mut.zx:74,81` 亦硬编码 `31`，而 `packages/core/src/function_table/` 仅存裸 `mut_masks: u32[]` 缺少单一事实源常量；改法：在 `packages/core/src/function_table/` 抽出 `mut_multi_param_bit` 与 `mut_max_params = 31` 供 `compiler` 与 `genz` 共用。（2）`privates/const.zx:3-4` 文案 `"functions support at most 31 parameters with 'mut'"` 在仅 1 个 `mut` 形参但总参数数达 32（触发 `cur.pos >= 31 && has_mut`）时语义偏误；改为明确表述“含 `mut` 形参的函数最多支持 31 个参数”。验收：全仓消除重复 `0x80000000` `mut_mask` 局部常量，补充 1 `mut` + 31 只读参数负例文案校验且 `test-mut` 全绿。

## 3. 继续执行指引

- **无需中止或改道**：继续完成 `plan-603` 剩余 3 批 `packages/test` 套件、2× 严格空闲 `smoke_stage1.py`（核实 `<= 12.0s / 1200MB` 与 `ast_check=PASS`）、合入 `DX-47` 并连同工作区未提交的 `DX-46`/`BS-1` 一起收口提交；随后按 `HANDOFF.md` 推进 `BS-2` / `DX-45(1)` / `BS-1a` / `DX-46` 及 `MVS-5..7`。
