# 行为健康诊断

- **最新更新时间**：`2026-12-10 20:14`
- **当前状态**：**Waves 262–266 主线特征交付合规（已交付 Ergonomics A1/E5/B 与整数拓宽 W1/W2），Wave 267（RX 标签联合 Switch C1）`w267-stage1` 已构建（16:01，`smoke_stage1.py` `10.05s / 293MB / 10.86MB`），但目标会话 `db2b3f09` 自 `16:03:48`（`2026-12-10T21:03:48Z`）起已在 `RUN_STATE_IDLE` 连续停滞约 `250 分钟`（`16:16` 外部终止死锁 `task-56468`/PID `18190` 后约 `237 分钟`仍未能唤醒，因仅产生 `MESSAGE_PRIORITY_LOW` 取消事件且跨项目消息 `fa500435 != afe16f75` 受隔离边界阻断）；同时 `docs/perf_rss_100x_diagnosis.md` 第五节连续 9 波断更/失配（`W258–W259` 嵌套括号破坏解析、`W260–W266` 缺失致周期报告回退至 `W257`、连续 7 波缺失端到端 `zray -> bin`、W263+ `+41~52 MB` RSS 抬升未归因）、`docs/todos_self_hosted.md` 拓宽 W1/W2 未勾选 `[x]`，以及 `.zig-cache`（`test/o=7,204`、`cli/o=1,850`、`compiler/o=839`）膨胀待清理（(a)/(b)/(d)/(f)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal` + `Gemini 4 Hydrogen (High)`；最新用户需求涵盖 [user_request.log](user_request.log) 全量排期及 `/be-delusional` 端到端 `zray -> bin` `100x` 目标；手工 `/goal` 会话免除 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；总行数/步数 `56,472` / `max_step=56,471`、`107` 次 `CHECKPOINT` 压缩、最新上下文 `69,800` tokens；自 `16:03:48` 起连续停滞 `~250 分钟` 于 `RUN_STATE_IDLE`，当前 `worktrees=0`、`serve_procs=0`、`zig_procs=0`、活跃子会话 `0`）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保留）**：
    - **Waves 262–266 严格按用户排期交付**：`d58cf2f10`（W262 Ergonomics A1：`10.29s / 241MB / 10.83MB`）→ `bea0c87b2`（W263 E5 灵活换行：`10.48s / 287MB / 10.83MB`）→ `2efc3a03e`（W264 整数拓宽 W1：`10.55s / 292MB / 10.83MB`）→ `d5521e050`（W265 整数拓宽 W2：`10.43s / 292MB / 10.81MB`）→ `3924c2fcc`（W266 Ergonomics B：`9.80s / 282MB / 10.84MB`）。
    - **Wave 267（`docs/zx_union_switch_literals_find_plan.md` Part C1）主线合规**：`w267-stage1` 已存在于 `.zig-cache/verification-tmp/w267-stage1/bin/zxc-bootstrap`（Dec 10 16:01，`11,387,920 B`），第 `56448` 步已通过 `smoke_stage1.py`（`wall=10.05s max_rss=293MB bin=10.86MB`）；当前未提交工作区源码改动通过 `REPO_RULES=PASS` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve` `AUDIT=PASS`（`PROD_ZIG +75/-12 NET=+63`、`MAX_SINGLE=+27 <= 50`、`SEED_NET=+0`、`EFF_RX_ZX=+785`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`unref=0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
2. **(a)/(f) `db2b3f09` 终止死锁任务后仍未能自唤醒，已在 `RUN_STATE_IDLE` 停滞约 `250 分钟`**：
    - `16:03:32` 启动的裸 `grep -rn`（`task-56468` / PID `18190`）在未设 `NotificationTimeoutSeconds` 与 `run_bounded.py` 看门狗的情况下扫描未排除的 `packages/test/.zig-cache`（`7,204` 个 `o` 目录）并死锁，`16:16:47` 监控员终止 PID `18190`；
    - 由于外部 `SIGTERM` 取消后台任务仅生成 `MESSAGE_PRIORITY_LOW` 事件，无法唤醒已处于 `RUN_STATE_IDLE` 的主会话，且监控会话（`projectId: fa500435`）与目标会话（`projectId: afe16f75`）跨项目隔离且无 `SendMessage` 通道，导致 `db2b3f09` 自 `16:03:48` 至今（`20:14`）已连续停滞约 `250 分钟`（仍停留在 `test-rx-union-switch` 3 项报错分析阶段，连续 4 小时零步推进）；近 2 小时内无其他项目会话活动或并发撞车。
3. **(b)/(f) `docs/perf_rss_100x_diagnosis.md` 第五节断更/失配且缺少端到端 `zray -> bin` 覆盖**：
    - 第五节汇总表中 **Wave 258、Wave 259** 首列仍保留嵌套中文括号，导致 `parse_docs.ts` 正则 `WAVE_ROW_RE` 提前截断；**Wave 260–261** 仅记于 6.2 节、**Wave 262–266** 完全缺席第五节，`insert.ts` 周期报表因此回退至 `W257`（遗漏 `W258–W266` 共 9 波）；
    - 自 Wave 259 后连续 **7 波（W260–W266，含在途 W267）** 缺失 `calc.zx` 与 `zxc-bootstrap` 端到端冷 `zray -> bin` 实测，且 W263 起 `main.json` 峰值 RSS 从 `241 MB` 抬升至 `282–293 MB`（`+41~52 MB`，虽未破 `1200 MB` 红线或 `>1.5x` 阈值，但尚未归因）；另 [docs/todos_self_hosted.md](todos_self_hosted.md) 中整数拓宽 Phase 1/2 复选框尚未随 W264–W265 勾选 `[x]`。
4. **(d) `.zig-cache` 缓存膨胀仍未清理**：
    - `packages/test/.zig-cache/o` 累积 `7,204` 个目录、`packages/cli/.zig-cache/o` `1,850` 个、`packages/compiler/.zig-cache/o` `839` 个，待 Wave 267 收口间隙按 `.zig-cache/.cleanup-keep`（仅保留 `w259-stage3`）清理（切勿在 W267 收口前误删 `w267-stage1`）。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **立即恢复 Wave 267（`test-rx-union-switch` 收尾）并严格禁用无超时后台任务**：
    - 改用毫秒级 `git grep -n "IncompleteFlow\|every RX path must return Output" -- packages/test/ packages/compiler/src/rx/` 定位诊断字符串，完成 Wave 267 测试修复与 `smoke_stage1.py` / 对应 Tier 1 套件验收；
    - 今后所有后台命令、构建与扫描必须经 `scripts/run_bounded.py --timeout` 并显式设置 `NotificationTimeoutSeconds`，严禁再启动无超时保护的扫描或对未排除 `.zig-cache/`/`zig-out/`/`.zxc/` 运行 `grep -r`/`find`/`du`（防止再次触发死锁与外部强杀后 `MESSAGE_PRIORITY_LOW` 永久挂起）。
2. **在 Wave 267 提交前修复并补齐 `docs/perf_rss_100x_diagnosis.md` 第五节台账与清单状态**：
    - 移除 [docs/perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节 **Wave 258、Wave 259** 首列 `（...）` 内的嵌套中文括号，并将 **Wave 260–266 及 Wave 267** 实测行规范写入第五节汇总表，同时核对勾选 [docs/todos_self_hosted.md](todos_self_hosted.md) 已完成的整数拓宽 Phase 1/2 `[x]`；
    - 在按 [HANDOFF.md](自举执行计划/HANDOFF.md) §3 完成本批语法前置波后执行合并 **Tier 2** `stage0` 晋升时，务必执行 **3 轮端到端冷 `zray -> bin`**（`calc.zx` 全冷/B1/热 + `zxc-bootstrap` 冷构建 `/usr/bin/time -l`），并排查定位 W263 起 `main.json` RSS 从 `241 MB -> 282–293 MB` 抬升的原因。
3. **收口间隙清理过期 `.zig-cache` 并保持协作纪律**：
    - Wave 267 验收通过后运行 `python3 scripts/clean_build_artifacts.py --apply`（`.zig-cache/.cleanup-keep` 仅保留 `w259-stage3`）释放过期缓存；
    - 保持手工 `/goal` 会话运行（严禁调用 `relay_goal_session.py`），子智能体/Swarm 完成后立即 `kill`，严守 `workspace="inherit"`、`ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与四类越界零新增。

## 3. 使用说明

- **监控员触发提醒**：每小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
