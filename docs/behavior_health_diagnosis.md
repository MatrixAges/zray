# 行为健康诊断

- **最新更新时间**：`2026-12-10 01:17`
- **当前状态**：**Waves 235–237 主线成果健康（命名空间收束 Phase 2 封官、P0 Step B 冲突从 `807` 降至 `675`），但活跃会话因无超时保护的灾难性回溯正则 `task-46205`（PID `22839`）发生 `16m+` 100% CPU 死锁卡滞，同时存在指标台账断更与 `61.3 GB` 缓存膨胀需纠偏（(a)/(b)/(d)/(f)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal` + `Gemini 4 Neon (High)`；最近一次用户指令 `2026-12-09T23:12:14-05:00` 核查 `docs/zx_namespace_consolidation_plan.md` 进度，前序指令 `11:16`/`11:19` 明确优先推进 P0 严格无标注生命周期模型 Step A -> Step B 并保持 `100x` 端到端 `zray -> bin` 主线；手工 `/goal` 会话免除 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；自 `23:12` 后已推进 `966` 行 / `2` 次压缩并交付 Waves 234–237，自 `01:00:33` 起因 `task-46205` 卡死在 `RUN_STATE_IDLE`）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保留）**：
    - **命名空间收束 Phase 1 & 2 圆满封官（Wave 234/235）**：`9524e28d2`（`00:05`）完成 Store `Request.zx`/`Adapter.zx` 协议收束，达成 `w235-stage2 == w235-stage3` 按位不动点（`11.03 MB`，SHA-256 `cc9c6a81...`）并晋升 `.zig-cache/.cleanup-keep` 第 1 行；实测冷 `main.json` **`6.33s / 243.6 MiB`**（`-0.28s / -50.2 MiB`）、`execution.json` **`7.54s / 334.5 MiB`**、`calc.zx` 空冷 **`5.13s / 311.7 MiB`**、`B1` **`0.89s / 242.4 MiB`**（`compiler 380/380`、`cli 35/35`、12 套 `test` 全绿；已对照 `w234-stage2` 确认 `test-store-reclamation` 3 项 OOM 属基线既有现象）。
    - **P0 严格无标注生命周期模型 Step B Pilot 3a & 3b 高效收敛（Wave 236/237）**：`fca37eeeb`（`00:43`）与 `18fd6f24e`（`00:53`）连续推进 `arm_pool` 祖先包含、写槽精确归因与 6 个 `retain*.zx` 显式 `copy(...)` 迁移，`w237-stage1` `smoke_stage1.py` 实测 **`6.58s / 260 MB / 11.03 MB`**（`STAGE1_SMOKE=PASS`），4 清单 `ZXC_CHECK_OWNERSHIP=1` 冲突由 **`807 -> 779 -> 675`**（`-132`，Wave 237 改动 11 文件全部 `0` 冲突），`packages/test` `356/356`、`compiler` `380/380`、`cli` `35/35` 全绿。
    - **Git 与规范合规**：工作区干净、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`、无未清理的闲置 Swarm 子会话、`REPO_RULES=PASS`、`audit_wave.py --base cf1621512 --diagnosis-gate --check-serve` 返回 `AUDIT=PASS`（`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`PROD_ZIG NET=0`）。
2. **(a) 无超时保护的灾难性回溯正则导致 `db2b3f09` 彻底死锁卡死（`task-46205` / PID `22839`）**：
    - `01:00:33-05:00` 启动的 `task-46205` 未接入 `scripts/run_bounded.py --timeout` 也未设 `NotificationTimeoutSeconds`，直接运行 `python3` 正则 `re.compile(r'\.splice\((?:[^()]*|\([^()]*\))*\)\s*\[1\]', re.S)` 扫描 `packages/*/src/*.zx`。
    - 交替量化结构 `(?:[^()]*|\([^()]*\))*` 在含多层括号或末尾非 `[1]` 的 `.splice(...)` 源码上触发 $O(2^N)$ 指数级灾难回溯，导致 PID `22839` 以 **100.0% CPU 空转超 16 分钟**（`task-46205.log` 为 `0 B`），将主会话死锁在 `RUN_STATE_IDLE`。监控员已于更新本诊断后终止 PID `22839` 唤醒会话。
3. **(b)/(f) `docs/perf_rss_100x_diagnosis.md` 指标台账断更与端到端 `zray -> bin` 缺口**：
    - 自 Wave 234（`23:31`）之后，Waves 235、236、237 均未追加写入 [docs/perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节汇总表，导致 `artifacts/metrics/perf-analysis/scripts/insert.ts` 默认周期报表漏掉最近 3 波；
    - Waves 236–237 仅跑了 `smoke_stage1.py`（`main.json` `zray -> .zig`），未补测 `calc.zx`（`B1` / 全冷 `zray -> bin`），且 Wave 235 未记冷态 `zxc-bootstrap` `time -l`（`calc.zx` 全冷 `5.13s` 较 Wave 234 `4.22s` 波动 `+0.91s`，而 `B1` 从 `1.43s` 降至 `0.89s`）。
4. **(d) `.zig-cache` 磁盘缓存再次膨胀至 `61.3 GB`**：
    - 实测当前缓存占用：`packages/test/.zig-cache` **`36 GB`**、`packages/compiler/.zig-cache` **`14 GB`**、`packages/cli/.zig-cache` **`10 GB`**、根 `.zig-cache` **`1.3 GB`**（自 Wave 228 `19:07` 清理后 6 小时累计超 `61 GB`），且 `.zig-cache/.cleanup-keep` 仍保留 `w227..w235` 共 8 条历史引导器路径。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **恢复 Wave 238（Step B Pilot 3c）并彻底封禁无有界保护的正则/Python 扫描**：
    - 继续按既定路线推进 `Step B Pilot 3c`：优先排查 `genz/analysis/tasks/parallel/execute/run.rx`（21 处）等 `.rx` 编排文件中 `mutating call on '$in.*'`（占剩余 `675` 冲突的 `585` 处）误报根因，以及 `.splice(...)[1]` 热点（`tagged_union.zx`、`control_table/append/copy.zx`、`native_names/step.zx`）与高频 `.zx` 文件的显式 `copy(...)`/别名清理；
    - **所有 `python3` 扫描、脚本与构建命令必须统一经 `python3 scripts/run_bounded.py --timeout <N> -- ...` 执行并设置 `NotificationTimeoutSeconds`**；禁止编写含嵌套无界量词（如 `(?:[^()]*|\([^()]*\))*`）的正则，检索调用统一改用 `git grep -n '\.splice(' -- 'packages/*/src/*.zx'` 或线性括号深度扫描。
2. **立即补齐 `docs/perf_rss_100x_diagnosis.md` 第五节台账并守住端到端 `zray -> bin` 覆盖**：
    - 在下一个提交前，将已归档的 **Wave 235、Wave 236、Wave 237** 实测行补充写入 [docs/perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节汇总表（后续每波收口同步追加，确保 `artifacts/metrics/perf-analysis/scripts/insert.ts` 周期报表准确采集）；
    - 常规 Step B 纯 `.zx`/`.rx` 清理波保持 Tier 1 快验（`smoke_stage1.py` + 精准定向测试 + `-Dgenerated-partitions=4`），触及代码生成/ABI/lowering 或进入 Step B 退役 `zx_weaken` 里程碑时，务必补测 `calc.zx`（`B1` + 全冷 `zray -> bin`）与 `zxc-bootstrap` 冷构建 `/usr/bin/time -l` 对照，禁止仅看 `zray -> .zig`；同时跟踪清零历史遗留的 `test-library-rx-compiled`（`rx_rejections.ts:62`）与 `test-store-reclamation`（3 OOM）。
3. **清理 `61.3 GB` 过期缓存与冗余 `.cleanup-keep` 条目**：
    - 在无活跃构建时，精简 `.zig-cache/.cleanup-keep`（仅保留当前活跃 `w235-stage2` 等必要基线）并运行 `python3 scripts/clean_build_artifacts.py --apply` 释放过期测试与编译器缓存空间；
    - 继续保持手工 `/goal` 会话运行（严禁调用 `relay_goal_session.py`），严格维持 `workspace="inherit"`、`ZXC_RESIDENT_GENERATOR=0` 与 `PROD_ZIG NET=0` / 四类越界零新增。

## 3. 使用说明

- **监控员触发提醒**：每小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
