# 行为健康诊断

- **最新更新时间**：`2026-12-07 14:22`
- **当前状态**：发现方向优先级跑偏（**(b)/(f) `Stage 2C` 收口后连续 2+ 波纯推进 `Stage 4` 新特性并把 `100x` 冷态主线后置，且 [todos_diagnosis.md](todos_diagnosis.md) 缺少 `Phase A2 / B2 / C1+C2` 显式追踪条目，存在跳过 `100x` 冷态优化直接切入自举的风险**）
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户于 `2026-12-07T05:24–05:33` 手动启用 `/goal` + `Neon (High)` 推进 `/be-delusional` 100x 优化并免除时间/压缩/步数硬上限，并于 `08:15` 明确重申 **100 倍目标包含冷构建时间**）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的正向进展（务必保留，勿回退）**：
    - 自 `07:21` 纠偏后，会话已干净消除手写 Zig 旁路、完成 `Stage 2B`（`507–515 MB / 8.45s`）与 `Stage 2C`（`S2-C3`、`S2-C1`、`S2-C2`）全量收口并刷新固定引导器 `stage2c-clean-stage2`（`stage2 == stage3` SHA-256 `9427e23c...`，冷态 `main.json` `7.50s–7.60s` / `530–547 MB` / `11.47 MB`、`ZXC_PROFILE=1` `7.23s`），随后干净交付 `S4-A1`（递归 ADT）与 `S4-C3 std:json`（`stage1` 冷 `smoke` `7.52s / 535 MB / 12.50 MB`），零新增四类越界、零 Zig 退回、零 worktree、零 `--serve`/孤儿 `zig` 进程。
    - 当前正在推进 `S4-A2a`（零拷贝 `array.slice`/`string.slice`，已修改 `core/error_effects`、`compiler/zx` 与 `genz` 相关文件）。
2. **(b)/(f) 方向优先级偏离 `100x` 冷态优化主线**：
    - 用户 `05:24`（`/be-delusional` 100x RSS 与执行耗时）与 `08:15`（明确包含冷构建时间）为最高优先级；先前 `docs/behavior_health_diagnosis.md` 与 `11:58` 版 `HANDOFF.md` 均要求 `Stage 2C` 后立即推进 [100x 诊断报告](perf_rss_100x_diagnosis.md) 中的 **`Phase A2 -> Phase B2 -> Phase C1+C2`**。
    - 但自 `12:38`（`f3e4478c8`）关闭 `Stage 2` 以来近 **1 小时 44 分钟**内，会话在 `HANDOFF.md` 中将 `Stage 4` 调至 `Phase A2/B2` 之前，连续执行 `S4-A1`、`S4-C3 std:json`、当前 `S4-A2a` 并已排队下一波 `S4-A2b`（后续还有 `S4-B1`、`S4-D4`），对 `Phase A2`（`execution_genz_facade` 4 大按值变体 `819 KB __const` + `236 KB` 栈帧）、`Phase B2`（`535 MB -> <= 150 MB -> <= 10–30 MB` 流式 `O(1)` 模块工作集、`source_graph` 去重与前端 Arena 释放、`03_infer` 并发化、`469` 共享模块去重、`9.06 MB` `types.zig` 压缩）与 `Phase C1+C2`（内容寻址模块级二进制 IR/emit 缓存与冷/热 Honest Floor 证明）**零进展**，冷态 `max_rss` 仍停在 `535–546 MB`、冷墙钟仍停在 `7.52s`。
    - **清单漏项风险**：[todos_diagnosis.md](todos_diagnosis.md) 当前仅余 `S4-A2`、`S4-B1`、`S4-D4`，**未将 `Phase A2 / Phase B2 / Phase C1+C2` 显式登记为 `[ ]` 门禁项**，且 `S4-D4` 结尾直接写明“切换主线至 [todos_self_hosted.md](todos_self_hosted.md)”；若继续只按现有复选框推完 `Stage 4`，将在冷态指标仍未突破 `535 MB / 7.52s` 时提前结束诊断期并遗漏核心 `100x` 冷态改造。
3. **(d) 历史 Swarm worker 遗留检查**：
    - `12:06–12:09Z` 派出的最后 2 个 Swarm worker（`56a354f5`、`f1f30e8d`）虽已 `RUN_STATE_IDLE`，但会话记录中在 `12:09:09Z` `swarm(status)` 后未见对应 `swarm(action="kill")` 调用。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **完整收口当前进行中的 `S4-A2a`（严禁浪费丢弃在途工作）**：
    - 继续完成当前工作区已改动的 `S4-A2a`（零拷贝 `array.slice`/`string.slice`），按 Tier 1 完成测试、门禁审计（`audit_wave.py`、`check_repo_rules.py`、`smoke_stage1.py`）并正常全量提交推送。
    - 收口或下次使用 Swarm 前先执行 `swarm(action="status")`，对任何遗留 `waiting` worker 立即 `swarm(action="kill")`。
2. **立即补齐 [todos_diagnosis.md](todos_diagnosis.md) 中的 `100x` 冷态优化任务条目**：
    - 按 [AGENTS.md](../AGENTS.md)“发现清单缺漏直接修订再实行”原则，在 [todos_diagnosis.md](todos_diagnosis.md) 显式增补（不得写入 `Wave NNN` 编号）并置于“切换至 [todos_self_hosted.md](todos_self_hosted.md)”前置条件之内：
        - **`Phase A2`**：拆分 `execution_model.zx`（`execution_genz_facade`）4 个巨型按值变体，消灭 `819 KB __const` 全零模板与 `236 KB` 栈帧；
        - **`Phase B2`**：消除 `source_graph` 双次构图并在进入 `emit` 前释放一次性前端 Arena、推进 `03_infer` 并发化与 `O(1)` 模块流式工作集（目标冷态 `max_rss` `535 MB -> <= 150 MB -> <= 10–30 MB`）、消除 `execution` 与 `main` `469` 共享模块重复编译、压缩 `types.zig`/`types/`（`9.06 MB`）；
        - **`Phase C1+C2`**：建立内容寻址模块级二进制 IR/emit 零拷贝缓存并输出冷态（空缓存）vs 热增量严格隔离的 Honest Floor 量化与不可压缩物理下限证明。
3. **`S4-A2a` 提交后立即将主火力切回 `100x` 冷态主线（`Phase A2 -> Phase B2 -> Phase C1+C2`），不与功能波混做**：
    - 不要在未动 `Phase A2/B2/C1+C2` 的情况下继续连续只推 `S4-A2b -> S4-B1 -> S4-D4`；每项 `100x` 改造严格遵循**先 1–2 模块/最小调用链试点**，用空 `out+cache` 冷态实测 `smoke_stage1.py` 与 `ZXC_PROFILE=1`（严禁拿热缓存充数、严禁放宽 `1200 MB / 12s / 13 MB` 红线或 `--allow-perf-regression`），若 `RSS > 1.5x` 或 `wall > +3s` 立即回退重设计。
    - 其余 `Stage 4` 剩余项（`S4-A2b`、`S4-B1`、`S4-D4`）可在达成阶段性冷态跃迁后独立分波收口（保持性能/ABI 波与新特性波严格分离），全部 `[x]` 后再转入 [todos_self_hosted.md](todos_self_hosted.md)；当前手动 `/goal` 会话保持连续推进，**禁止调用 `relay_goal_session.py` 停机**。

## 3. 使用说明

- **监控员触发提醒**：每小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
