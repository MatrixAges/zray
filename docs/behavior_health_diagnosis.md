# 行为健康诊断

- **最新更新时间**：`2026-12-12 22:45`
- **当前状态**：**目标会话 `db2b3f09` 在 W362–W366 已高质量清零 18:45 全部 3 项跑偏，当前正推进 W367（`S1d`：slice 版本号/`StateConflict`/绝对写入自动改写/`.rodata` 审计，`PROD_ZIG=0`），整体健康、请勿停机或回退；仅存在 2 项需在 W367 收口及 `S1` 闭环时顺手补正的台账与体积余量问题：(1) 性能台账漏记——W364 压缩后 W365（`20fb1a5e8`）与 W366（`bdfa31069`）均漏写了 [perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节，且 W367 计划亦未列入该文件，导致本周期健康看板退回显示 W364（(f)）；(2) 产物体积余量收窄——`zxc-bootstrap` 在 W366 已升至 `12.57 MB`（距 `13.00 MB` 硬红线仅余 `0.43 MB`），后续仍有 `S1e`（`apply`/FBIP/`createAdapter`）与 `S2`（`Provider` 单态化）增量（(b)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前正验证 W367 `S1d`；无多余 git worktree、无残留 `--serve`/`zig` 进程、无未清理 Swarm worker）

## 1. 核查发现的既得成果与待补正事实

1. **已验证的既得成果（健康，务必保留并继续推进）**：
    - **18:45 纠偏已全部落地**：W362（`f7eed9bb2`）将 `state_hooks.zig` 从 1,779 行压至 236 行薄宿主、迁入 36 个纯 `.zx`/`.rx` 模块（`PROD_ZIG -1,463L`）；W363（`d2fbd9894`）补齐 `driver_equivalence_test.zig` 与 `runtime_e2e_test.ts`、清零 `test-rx-task-output` 既有红灯、完成全量 12/12 `verify_tier1.py`（无 `--skip-tests`）与 `calc.zx` + 冷 `bin/zxc-bootstrap` 端到端 `zray -> bin` 实测并勾选 `S0 [x]`；W364（`09358336b`）执行了 `clean_build_artifacts.py --apply`（当前零 >6h 过期缓存）。
    - **`S1` 主线严谨推进**：W364（`S1a` `RootCell` 单根指针，`PROD_ZIG=0`）、W365（`S1b` 多 slice 原子写，`PROD_ZIG=0`）、W366（`S1c` `<Transaction>`，`PROD_ZIG=+90`/`MAX_SINGLE=+39`/`EFF_RX_ZX=+806`）及在编 W367（`S1d`，`PROD_ZIG=0`）均跑完整 12/12 `verify_tier1.py`、`smoke_stage1.py` 稳定在 `10.60–10.67s / 270 MB`、`report_unreferenced` 维持 `0f/0e`、四类越界与 `op_switch` 均为 `+0`。
2. **(f) `docs/perf_rss_100x_diagnosis.md` 第五节连漏 W365 与 W366**：
    - W364 完成后触发上下文压缩，随后的 W365（`21:37`）与 W366（`22:32`）虽更新了 `wave-365.md`/`wave-366.md` 与 `HANDOFF.md`，但均未向 [perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节追加单波行（W367 计划亦漏列该步）。由于 `insert.ts` 仅从该表解析波次，导致当前周期巡检看板无法捕获 W365–W366 实测数据而回退展示 W364。
3. **(b) `zxc-bootstrap` 体积逼近 `13.00 MB` 红线（余 `0.43 MB`）**：
    - 产物从 W350 `12.19 MB` -> W363 `12.47 MB` -> W364/365 `12.54 MB` -> W366 **`12.57 MB`**，距 `13.00 MB` 仅余 **`0.43 MB`**，而 `S1d`/`S1e`（`apply`、FBIP、`createAdapter`）及后续 `S2`（`Provider` 单态化）仍会引入代码生成增量；同时自 W363 起已隔 3 波未测端到端 `zray -> bin`。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **不停机、不回退，正常收口 W367（`S1d`）并接续 W368（`S1e`）**：
    - 保留当前全部 W367 `S1d` 改动并按原计划完成验证与提交；随后按 `HANDOFF.md` 继续推进 W368（`S1e`：`createAdapter`、去函数化提交锁内 `apply`、FBIP -> 勾选 `S1 [x]`）。
2. **在 W367 收口时一次性补录 `docs/perf_rss_100x_diagnosis.md` 第五节并恢复每波同步**：
    - W367 提交前，从已提交的 [wave-365.md](自举执行计划/waves/wave-365.md)、[wave-366.md](自举执行计划/waves/wave-366.md) 与本波 `wave-367.md` 中**如实补齐 W365、W366 与 W367 三行**至 [perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节（格式保持 `| **Wave NNN**（...） | ... |` 以匹配 `parse_docs.ts` 正则），此后每波收口与 `HANDOFF.md` 一并更新，并在 `HANDOFF.md` 备注提醒以防上下文压缩后遗漏。
3. **盯紧 `13.00 MB` 体积余量并在 `S1` 闭环波补测端到端 `zray -> bin`**：
    - 若 W367/W368 后 `zxc-bootstrap` 体积 `>= 12.70 MB`，在进入 `S2` 前先排查可复用/去重生成路径以留足 `Provider` 单态化安全余量（严禁调宽 `smoke_stage1.py` 默认 `13.00 MB` 红线或使用 `--allow-perf-regression`）。
    - 在勾选 `S1 [x]` 的 `S1e`（W368）收口波中，闲时实测一次 **`calc.zx`（冷 `B1`/热）与冷 `bin/zxc-bootstrap` 端到端 `zray -> bin`** 并同步写入 `perf_rss_100x_diagnosis.md` 第五节，顺手运行一次 `clean_build_artifacts.py --apply` 清理过期测试缓存。
4. **保持手工 `/goal` 模式继续推进**：
    - `db2b3f09` 为手工开启的 `/goal` 会话，不适用 120m / 4 压缩 / 1200 步硬上限，严禁误停或调用 `relay_goal_session.py`。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
