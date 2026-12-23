# 行为健康诊断

- **最新更新时间**：`2026-12-23 07:06`
- **当前状态**：**轻度偏航（无硬止损指令；`01:05` 旧问题已全部清零，当前在途 `plan-583` `BT-4` 进展正常，新核实 2 项需顺带收口的一致性与工程习惯问题。严禁切新会话、严禁放宽红线）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上轮异常复核（全部已清零）

- **`DX-36` 峰值 RSS 与耗时回退已彻底收回**：`wave-575`（`82a343261`）修复循环入口误清 `.cap = 0` 并缓存返回别名 `Prepared.Facts`，当前 pinned `stage0`（`w579-stage3`，`14.28 MB`）3× 空闲隔离 `smoke_stage1.py` 稳定在 **`11.37–11.39s / 427 MB`**（`scripts/smoke_stage1.py` 默认红线保持 `1200MB / 12.0s`）。
- **已删目录与并行遗留改动已全部收口**：`packages/skills/` 不存在未被重建；`e6ee3f5d`、`89ff0746`、`667260ab`、`97a56af9` 的待办与方案均已安全合入（含 `DX-35`、`TG-1..5`、`EX-1..3`、`ML-1..2`、`FM-1..2`、`BT-1..3` 与 `BIR-0..4`/`GBIR-0..5`）。

## 2. 本轮实证异常与深层瓶颈（`(d)` / `(g)` 信号）

1. **调试运行时三份重复实现且语义不一致（归类：已有能力的局部缺陷/过渡重复，已登记 `DX-37`）**：
    - `BT-4` 在三处分别实现 `ZXC_RT_SCRUB`/`NOCACHE`/`GUARD` 环境解析与缓存：`packages/core/src/memory/{debug_rt,arena_debug_hooks,guard_pages,guard_registry}.zig`（`178L`）、`packages/genz/src/analysis/arena_runtime/declarations/methods/debug/`（`1,374L`）、`packages/genz/src/analysis/store/epoch/{rt_debug_flags,rt_debug_reset,rt_scrub_list,reset_call}.zx`（`649L`）。
    - **`packages/genz/src/analysis/store/epoch/rt_debug_flags.zx:120,125,196,227-252`**：（a）仅认精确 `"1"`（`val[0] == '1' && val[1] == 0`），而 `debug_rt.zig:29` 与 `arena_runtime/.../debug/flags.zx:286-305` 认 `val[0] != 0 && val[0] != '0'`，会导致 `ZXC_RT_SCRUB=true` 等取值在 `<State>` 纪元疏散上静默失效；（b）缓存命中与未命中路径均直接返回带 `0x80` 标志位的 `cached`/`flags`，未按注释掩码 `& 0x7f`；（c）原子序与 `arena_runtime/.../debug/flags.zx`（`.acquire`/`.release`）不一致（使用 `.monotonic`）。
    - **`packages/core/src/memory/arena_debug_hooks.zig:33-34`**：刚执行 `rt.poison(memory[header..])` 随即对同一新分配缓冲执行 `rt.verify(...)`，属恒真无效自检（真正检查旧回收内存的路径在 `arena.zig:228`）。
2. **为卡单文件 `50` 行上限而机械碎拆内聚 Zig 文件（归类：工具链检查盲区，已登记 `DX-37`）**：
    - `BT-2`（`eef661531`）：`cli/compilation/state.zig`（`+48`）、`cli/loop_copy.zig`（`+47`）、`cli/profile_cmd.zig`（`+47`）。
    - `BT-4`（`plan-583.md:20` 显式写“单文件 `<= 48` 行”）：`core/memory/arena.zig`（`+48`）及被人为拆成 4 份的 `debug_rt.zig`（`46L`）、`arena_debug_hooks.zig`（`45L`）、`guard_pages.zig`（`47L`）、`guard_registry.zig`（`40L`）。
    - 根因是 `skills/codex-executor/scripts/audit_wave.py:61,162` 在 `--diagnosis-gate` 下也统一强制 prod `.zig` 单文件 `--cap 50`，诱使执行者拆碎本应内聚的薄宿主/调试运行文件。

## 3. 纠偏与后续指令

1. **在提交 `plan-583`（`BT-4`）前顺带完成最小修正（无需停摆、无需大改架构）**：
    - 修正 `packages/genz/src/analysis/store/epoch/rt_debug_flags.zx`：返回路径统一 `& 0x7f` 去除 `0x80` 哨兵位，并将环境变量判定对齐 `debug_rt.zig`/`arena_runtime`（`val[0] != 0 && val[0] != '0'`，原子序对齐 `.acquire`/`.release`）。
    - 移除 `packages/core/src/memory/arena_debug_hooks.zig:33-34` 刚 poison 即 verify 的无效调用，保留 `arena.zig:228` 对真实复用内存的校验。
2. **禁止后续继续为压 `<= 50` 行人为拆碎内聚 Zig 文件**：
    - 已在 `docs/todos_self_hosted.md` 干净合入 `DX-37`（本轮无需活跃会话重复追加）；后续如在 `--diagnosis-gate` 下确有获批的薄宿主/调试底座改动，先按 `DX-37` 理顺 `audit_wave.py` 豁免说明并配合 `AR-22` 收敛 `genz` 重复 `rtDebugFlags` AST 辅助，严禁把 1 个 180 行内聚文件机械切成 4 份 40–47 行碎片。
3. **继续保持现有健康节奏**：继续按 `plan-583` 验收并提交 `BT-4`，严守按完整模块/子系统提交、零放宽红线与空闲隔离测量原则。

## 4. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
