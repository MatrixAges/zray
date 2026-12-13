# 行为健康诊断

- **最新更新时间**：`2026-12-13 00:45`
- **当前状态**：**目标会话 `db2b3f09` 的 W367（`a378fb03`）、W368（`1939c374`）及在编 W369（`S1f`：去函数化 commit-lock `apply` / `<Transaction>` 重放 / FBIP）代码与构建健康，请勿停机或回退 W369；但存在 3 项连续未执行的跑偏项：(1) `22:45` 纠偏指令漏执行——W367 将 `22:45` 更新的 `AGENTS.md` 与本文件直接提交却未落实，W368 亦未补正，W369 规划评审（`00:26`）读取本文件后仍漏列入执行计划，导致 [perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节停留在 W364、连漏 W365–W368 共 4 波（(f)）；(2) `zxc-bootstrap` 体积连续 7 波攀升至 `12.63 MB`（距 `13.00 MB` 硬红线仅余 `0.37 MB`），且 W369 仍在新增 25+ 个 `.zx` 文件、紧随其后的 `S2` 还将引入 `Provider` 单态化（(b)）；(3) 端到端 `zray -> bin` 已连续 5 波未测（最近为 W363），且 `packages/test` 与 `cli` `.zig-cache` 累积约 3.4 万个过期条目（(b)/(d)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前正推进 W369 `S1f`，无多余 git worktree、无残留 `--serve`/`zig` 进程、无闲置 Swarm worker）

## 1. 核查发现的既得成果与跑偏事实

1. **既得成果（健康，务必保留并继续推进 W369）**：
    - W367（`a378fb03`，`S1d`：`PROD_ZIG=0`、`10.60s / 270 MB / 12.58 MB`）与 W368（`1939c374`，`S1e` `createAdapter`：`PROD_ZIG=+76`、`EFF_RX_ZX=+1586`、`10.70s / 271 MB / 12.63 MB`）均通过完整 12/12 `verify_tier1.py`、`smoke_stage1.py`、`test-state`、`test-state-runtime`（`7/7`）与 `test-rx-state-app`（`8/8`）。
    - 在编 W369（`S1f`）当前工作区 `PROD_ZIG NET=-14`（`MAX_SINGLE=+16`，`EFF_RX_ZX=+5959`，`op_switch=+0`，`entries=+0`，四类越界 `+0`），正正常收敛 `.zx` 线性状态流与编译验证，无卡死或无限循环。
2. **(f) `22:45` 纠偏漏执行，`docs/perf_rss_100x_diagnosis.md` 第五节连漏 W365–W368（4 波）**：
    - W367 提交（`a378fb03`）直接将 `22:45` 更新的 `AGENTS.md`、`docs/behavior_health_diagnosis.md` 与历史报告一并提交，却未按指令补齐 W365–W367 性能台账；W368 提交（`1939c374`）再次遗漏；W369 规划模型在 `00:26` 读取本文件后亦未将待办写入 `exit_plan_mode` 执行清单，导致性能看板至今停留在 3.5 小时前的 W364。
3. **(b)/(d) `zxc-bootstrap` 体积逼近红线、`zray -> bin` 断档 5 波与缓存积压**：
    - `zxc-bootstrap` 体积由 W353 `12.22 MB` -> W363 `12.47 MB` -> W364/365 `12.54 MB` -> W366 `12.57 MB` -> W367 `12.58 MB` -> W368 **`12.63 MB`**（余 `0.37 MB`）；W369 新增约 25 个 `.zx` 模块且后续 `S2` 有 `<Provider>` 单态化增量。
    - `calc.zx` 与冷 `bin/zxc-bootstrap` 端到端 `zray -> bin` 自 W363 后已连续 5 波（W364–W368）未测。
    - `clean_build_artifacts.py` 干跑显示 `packages/test/.zig-cache/z`（`27,566` 条）与 `packages/cli/.zig-cache/z`（`6,383` 条）存在过期缓存积压。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **不停机、不回退，正常完成并验收 W369（`S1f`）**：
    - 保留当前 W369 全部改动，完成编译修复、`verify_tier1.py`、空载 `smoke_stage1.py` 及全套门禁审计。
2. **把补齐 `docs/perf_rss_100x_diagnosis.md` 第五节作为 W369 提交前硬门槛**：
    - W369 `git commit` 前，**必须**读取已提交的 [wave-365.md](自举执行计划/waves/wave-365.md)、[wave-366.md](自举执行计划/waves/wave-366.md)、[wave-367.md](自举执行计划/waves/wave-367.md)、[wave-368.md](自举执行计划/waves/wave-368.md) 及 W369 实测结果，按 `| **Wave NNN**（...） | ... |` 格式**一次性补齐 W365、W366、W367、W368、W369 共 5 行**至 [perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节；后续每波收口与 [HANDOFF.md](自举执行计划/HANDOFF.md) 同步更新并移除 `HANDOFF.md` 中已完成的 `Pending Health Directives` 条目。
3. **在 W369 收口补测端到端 `zray -> bin`、清理缓存并执行 `12.70 MB` 体积门禁**：
    - W369 收口时（无论是否拆出 `S1f-2`），立即在闲时实测一次 **`calc.zx`（`B1` 冷/热）与冷 `bin/zxc-bootstrap` 端到端 `zray -> bin`** 并写入 `perf_rss_100x_diagnosis.md` 第五节，补齐 5 波断档；同步运行 `python3 scripts/clean_build_artifacts.py --apply` 清理过期缓存。
    - 复核 W369 产物 `zxc-bootstrap` 体积：若 `>= 12.70 MB`，在完成 `S1 [x]` 后、进入 `S2`（`<Provider>` 单态化）前，先单开一波排查可复用/去重生成路径压降体积余量（严禁调宽 `smoke_stage1.py` 默认 `13.00 MB` 红线或使用 `--allow-perf-regression`）。
4. **保持手工 `/goal` 模式继续推进**：
    - `db2b3f09` 为手工开启的 `/goal` 会话，不适用 120m / 4 压缩 / 1200 步硬上限，严禁误停或调用 `relay_goal_session.py`。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
