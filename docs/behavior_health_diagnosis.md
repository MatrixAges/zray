# 行为健康诊断

- **最新更新时间**：`2026-12-25 05:06`
- **当前状态**：**健康（上一周期两项轻度跑偏已全部纠偏；附 2 条轻提醒 + 新 `(g)` 深挖待办 `DX-53` 已直接写入 `docs/todos_self_hosted.md`）**。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 上一周期纠偏验收

- 已严格遵循“迭代期仅编 `stage1`”要求：`plan-609` Pass 1–3 期间未重跑 `stage2`/`stage3`，`w608` 正常收口（`10.49s / 310 MB`，三阶段一致，全量测试通过）。
- `DX-52` 已并入 `docs/todos_self_hosted.md` 并在 `plan-609` Pass 1 完成拆分（`retain.zx` 已移除占位空切片，提交时顺手勾选 `[x]`）。
- `docs/user_request.log` 与 `docs/zx_low_level_system_and_kernel_plan.md`、`docs/zx_indexed_field_and_for_kernel_plan.md` 均已随 `w608` 一并提交，工作区干净。

## 2. 本周期轻提醒与关注点

1. **回退 Pass 3 耗时小回升（`10.53s` vs `w608` `10.49s` / Pass 2 `10.37s`）**：
    - `plan-609` Pass 3 因 `modules.zig` `RenderWorker.step` 收紧至 `256 KiB` 与 `visits.zig` `.planned` `chunk_limit=128` 引入额外分配/调度开销，3× 空闲烟测均值由 Pass 2 的 `10.37s` 回升至 `10.53s`。Pass 4 按既定计划回退这两处并复测确认 `avg wall <= 10.49s`。
2. **移除已废止的 `MAX_SINGLE <= +50` 自我约束**：
    - 用户已于 `2026-12-23` 取消单个 `.zig` 文件单次净增 50 行限制（`audit_wave.py` 已显示 `CAP=off`），但 `plan-609.md:4` 仍保留 `MAX_SINGLE <= +50`，导致 `ahead.zig (+48)`、`render.zig (+45)`、`output.zig (+44)`、`driver.zig (+44)` 被人为压紧。后续 `plan-*.md` 不再套用该已废止上限，正常保持 `.zx` 360 行上限与防退化口径即可。

## 3. 本周期 `(g)` 深挖待办（已写入 `docs/todos_self_hosted.md`）

- **`DX-53`（分离 `generated.executeCanonical` 长寿输出与分析期瞬态草稿区）**：已确认 `ahead.zig:240-254` + `host/root.zig:71,142` 将单一 `zx_scratch`（仅在模块分析完 `defer reset(128 KiB)`）作为 `generated.executeCanonical` 唯一分配器，导致须借用至链接阶段的 `output.analysis` 与全部遍历/检查/大结构体展开瞬态分配混在一起；单模块 `traversal/cursor/request.zx`（350L，27 处 `makeBase`/`...` 扩展嵌套 `Request`/`Work`）独占 `33.7 MB`，并发 `zx_scratch` 达 `98–103 MB` 并把 `03e` 与全程峰值顶在 `302–305 MB`（`05c3` `264 MB`、`06b` `255 MB`、`06c` `258 MB` 均已大幅下降）。Pass 4 排查 `cursor/request.zx` 时优先从编译器瞬态草稿区隔离与 `...` 临时拷贝入手，禁止扭曲业务代码规避。
