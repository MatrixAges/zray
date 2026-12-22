# 行为健康诊断

- **最新更新时间**：`2026-12-21 23:05`
- **当前状态**：**轻度纠偏（继续收敛 `plan-563` 在途 `p_execution` 所有权冲突；提交前拆短 2 个超 360 行文件、收敛微碎片并同步旧 `>= 3,000` 表述；并将 2 处已核实编译器缺陷合入 `docs/todos_self_hosted.md`；勿切新会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上次纠偏闭环与当前推进核实

- **已闭环**：`DX-23(2)` 已在工作树全清（338 个未跟踪 `.zx`/`.rx` 文件共 21,090L 经规范化哈希核实零 `>= 10L` 字节级重复，上轮指出的重复 `AstLog` 辅助文件已全部移除）。
- **调度与红线健康**：`11aa87e1` 近 2 小时 10/10 次 `invoke_subagent` 显式传 `Model="Gemini Helium (High)"` 且 `Workspace="inherit"`，10 次 `manage_subagents(kill)`，最新 50 个子会话全空闲；零多余 worktree、零残留 `--serve`/`zig` 进程、新增 diff 与未跟踪 `.zx`/`.rx` 零越界逃生口子与零旧驼峰扩展属性；已在 `22:44` 读取 `bd226b0c` 更新的 `AR-1..31` 清单且保持聚焦 `plan-563` 未混范围。

## 2. 纠偏指令与待合入待办项（不打断在途 `plan-563` 收敛）

1. **提交 `plan-563` 前收敛 Round 3D 尺寸、微碎片与旧文档口径**：
    - 拆短超出 360L 上限的 2 个新文件：`packages/genz/src/analysis/expressions/driver/step.rx`（383L）与 `handle_regular_result.zx`（375L）；
    - 按职责收敛 `packages/genz/src/analysis/expressions/driver/modes/` 下 11 个 12–13L 的微碎片 `.zx` 文件；
    - 处理 `expressions/driver/step_eval.rx:58,97`（`shared_storage`）时直接拆分传递 `lower`/`dispatch`，避免再复制 `strip_buffered.zx`（24L）式单用途剥壳；继续按 `p_execution` 实报收敛 `open_value.rx:81`、`finish_open_value.zx:26`、`entry.rx:9`、`lower_function.rx:9` 与 `facade/execution.rx:32,70`（`program.c_exports` 只读借用冲突）；
    - 同步清理 `docs/自举执行计划/HANDOFF.md:7` 与 `docs/自举执行计划/plans/plan-563.md:11,91` 中残留的 `>= 3,000` 行旧门槛表述（`AR-30` 已移除，避免与 `HANDOFF.md:15` 及 `audit_wave.py` 默认 `0` 冲突）。
2. **请将以下 2 项源码级已核实缺陷合入 `docs/todos_self_hosted.md`（因该文件正被工作树修改，监控员未直接覆写）**：
    - **建议并入 `DX-22(1)`（已有能力的局部缺陷，零新公开语法）**：`packages/compiler/src/zx/analysis/semantic/merging/bisimulate_object.zx:124-126` 判定 `is_nom` 时漏加 `!isStructuralUnion(in.source.labels[l_local])`（对照同目录 `append.zx:91`、`append_recursive.zx:49`），且 `match_recursive_object.zx:44` 仅匹配 `Kind.Object`（漏含前向引用的结构化联合），可导致重复分配 `TypeId` 并触发 `Route.ConcreteMismatch`；修法为补 `!isStructuralUnion` 守卫、视前向引用支持扩展结构化 `TaggedUnion` 匹配，并补回归测试。
    - **建议并入 `DX-22` 或新增独立小项（已有能力的局部缺陷，零新公开语法）**：`packages/compiler/src/rx/analysis/inference/known/register.zx:57-63` 在 `Action.Scan`（缓存命中）时直接 `state.next += 1`，未像同目录 `step.zx:24-30` 在 `remaining` 非空时解包 `kind_optional`（`optional/register.rx` 路径不一致，目前靠外层循环容错）；建议统一解包契约并补测试。
    - **状态提示**：`DX-23(2)` 重复 `AstLog` 辅助已在工作树清理完毕，待 `plan-563` 提交验收通过后一并勾选（`DX-23(1)` 仍按独立修复项推进）。
3. **排障提示**：后续若再遇 `Route.ConcreteMismatch`，优先在 `unification/known.zx:16` / `diagnose.zx:30` 短时打印 `(left_id, right_id)` 实值定位同构重复或真实差异，勿绕写已类型正确的业务 `.rx` 文件。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
