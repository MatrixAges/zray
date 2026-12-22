# 行为健康诊断

- **最新更新时间**：`2026-12-22 17:08`
- **当前状态**：**健康（`15:05` 事项与 `AR-15`/`DX-24` 已合入；无止损指令，继续按 `plan-570` 正常收尾；严禁切新会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 当前进展核实

- `ac6d0869f` 已合入 `AR-15` + `DX-24`（全仓净删 `-1,314` 行），三阶段逐字节一致晋升 `w569-stage3`（`14.25 MB`）；空闲 3× `smoke_stage1.py` 为 `11.39s / 11.34s / 11.29s`（均值 **`11.34s`**，峰值 RSS **`425–428 MB`**），较上次 `11.26s` 慢 `0.08s`，距 `12.0s` 红线余量 **`0.66s`**，后续需持续留意耗时余量。
- `plan-570` 先建计划再按 4 轨并发推进并回收销毁全部子会话，首轮定向验证已通过 297/298 项，仅余 `dx123:1734`（`DX-28` 枚举穷举测试）正在定位。

## 2. 本轮新增待办与轻量提醒（不打断在途 `plan-570`）

1. **已自动排入 `DX-30`（[docs/todos_self_hosted.md](todos_self_hosted.md)）：自举 `std:*` 打包声明化（含 `std:bytes/scan`）、误导诊断修正与重复 `buildLineOffsets` 收口**：
    - 经源码核查，`packages/compiler/build/standard.zig:97-116` 硬编码 17 个 `bootstrap` 模块名单并漏掉 `packages/std/modules.json:22-25` 已注册的 `std:bytes/scan`（导致 `ST-2` 声称接入后编译器/`genz` 仍零调用方）。
    - `packages/compiler/src/zx/modules/project/execution/delivery/constants/const.zx:11,13` 对未入自举包的 `std:*` 误报 `external interfaces require a default function import` / `this module has no registered pure interfaces`，迫使本批在 `packages/genz/src/analysis/loop_copy/line_map.zx:28-45`（标量 `indexOfScalar` + `found.try_u32.or_zero` 静默截断）与 `packages/genz/src/zx/render.zig:158-170`（`+33` 行 Zig + `@intCast`）双份重写行首表。
    - **处置**：**严禁打断或在途 `plan-570` 中夹带修改 `standard.zig` / `delivery/`**；先完成 `dx123:1734` 与 `plan-570` 正常收口，晋升 `w570-stage3` 后再按 `DX-30` 独立处理。
2. **两项非阻断轻量提醒**：
    - **编辑前先做局部格式与 lint 检查**：本批集成期曾在 `line_map.zx` 上连续触发 4 次 `stage1` 重建才逐个清掉语法/lint 报错；后续修改 `.zx` 后先跑局部 `zxc format --write` 与 `zxc lint` 再启动 `stage1` 构建。
    - **后续顺手清理 `advisory.zx` 两处小债**：`packages/lint/src/policy/advisory.zx:281-283` 中 `throws()` 遇到嵌套 `Branch`/`Switch` 会提前停止下探（漏报 `if (s.err != 0) { if (...) throw ... }`），且第 `98`/`137` 行魔法数字 `13`/`14` 与 `packages/cli/src/cli/lint/policy/const.zx:27-29` 重复；待后续独立 lint 整理时收口。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
