# 行为健康诊断

- **最新更新时间**：`2026-12-12 04:45`
- **当前状态**：**目标会话 `db2b3f09` 代码主线与排期方向完全合规（W339–W341 收口 `walk`、W342–W344 完成管道 lint、W345 `8807a97a0` 交付生成器 G0 普查 `202` 命中，已遵循用户 `02:57` 决定保持 `walk` 并正常启动 W346 `function*` G1），请继续完成 W346 切勿停机或回退；存在 2 项台账与卫生跑偏需在 W346 收口时纠偏：(1) `docs/perf_rss_100x_diagnosis.md` 第五节在 W338 后连续 7 波（W339–W345）断更，致 2 小时巡检 `insert.ts` 退回 W338、无法抓取本周期全部波次（(b)/(f)）；(2) `.zig-cache` 积压约 9 万条过期项，且 `smoke` 墙钟从 `10.28s` 升至 `10.91s` / 体积 `11.88MB`，需守住 G1 内联体积红线并在后续 G1 Tier 2 晋升时补测端到端 `zray -> bin`（(b)/(d)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前正于 `packages/compiler` / `packages/lint` 推进 Wave 346 `zx_generators_plan.md` Milestone G1；无多余 git worktree、无残留 `--serve`/孤儿 zig 进程、无未清理 Swarm worker）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保留并继续）**：
    - **W339–W345 推进扎实且严格遵循用户最新拍板**：`495a0f7ef`–`edc9a7d0c`（W339–W341 完成 `genz`/`compiler` 遍历栈迁 `walk` 与 §4 规范收口，`100% [x]`）→ `59463d9fc`–`346182947`（W342–W344 完成 `test-pipeline`、`R1`–`R3` 语义 lint 与 3 处全仓改写，`PIPELINE_CENSUS=0`，`100% [x]`）→ `8807a97a0`（W345 落地 `semantic/generator/` 11 个 `.zx` 与 `test-generators` `3/3`，6 清单 `202` 候选，勾选 G0 `[x]`）；用户 `02:57` 于 `ffd82bf4` 与 `db2b3f09` 取消 `traverse` 改名后会话即时回退草稿并保持 `walk`。
    - **红线与门禁持续达标**：`HEAD~7..HEAD` 累积 `REPO_RULES=PASS`、`AUDIT=PASS`、6 清单 `[ownership-audit] total=0`、7 清单 `unref=0`、四类越界零新增。
2. **(b)/(f) `docs/perf_rss_100x_diagnosis.md` 第五节在 W338 后连续 7 波断更，致巡检看板丢失 W339–W345**：
    - 第五节汇总表仍停在 **Wave 338**（`02:51`）；`03:09` 会话在 W339 尾部读取该文件后被 `[plan review due]` 切入计划模式，恢复后漏写 W339 实测行，此后 **W339–W345（共 7 波）**均只写了 `docs/自举执行计划/waves/wave-NNN.md`，未写入 `docs/perf_rss_100x_diagnosis.md` 第五节；
    - `insert.ts`（`parse_docs.ts` `WAVE_ROW_RE`）仅解析第五节表格，本次巡检无法抓取 `03:10–04:40` 的 7 个波次，只见到 W338。
3. **(b)/(d) 体积/耗时小幅抬升与 `.zig-cache` 过期项积压**：
    - `smoke_stage1.py` 指标在 W345 升至 **`10.91s / 250MB / 11.88MB`**（W344 为 `10.28s / 248MB / 11.85MB`）；紧接的 W346 G1（推式融合内联）须严控内联体积，确保不突破 `13.00 MB / 12.00s` 红线；
    - `clean_build_artifacts.py` 扫描到约 **9.0 万** 条过期（`>6h`）缓存（`packages/test/.zig-cache/z` 57,187、`cli/.zig-cache/z` 30,107 等）；W336 至今已隔 9 波未跑端到端 `zray -> bin`。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **继续完成在途 Wave 346（`zx_generators_plan.md` G1），严守自举与体积红线（切勿停机或回退）**：
    - 完成 `function*` / `yield` / `yield*` / `Seq<T>` 实现与 `packages/test/tests/generators/**` 等价性/零分配/提前终止/反例全套验证；新 `stage0` 晋升前**自举源码严格零使用**新语法，并用 `smoke_stage1.py` 守住 `<= 12.00s / <= 1200 MB / <= 13.00 MB`（关注二进制增量）。
2. **Wave 346 提交前必须一次性补全 `docs/perf_rss_100x_diagnosis.md` 第五节 W339–W346**：
    - 严格按 `parse_docs.ts` `WAVE_ROW_RE` 格式（`| **Wave NNN**（...） | ... |`，首列括号内**禁止嵌套中文括号**）将 **Wave 339–345** 与本次 **Wave 346** 实测行补全写入 [docs/perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节，并在后续每一波提交前固定同步更新第五节，防止计划审阅切换打断后再次漏更。
3. **Wave 346 收口后清理过期缓存，并在 G1 Tier 2 晋升波补齐端到端 `zray -> bin` 实测**：
    - Wave 346 验收或紧随其后的 G1 合并 Tier 2 晋升波收口时执行 `python3 scripts/clean_build_artifacts.py --apply`（保留 `.zig-cache/.cleanup-keep` 中的有效基线）；
    - 在 G1 晋升 `stage0` 的 Tier 2 波中同步执行并登记 `calc.zx`（全冷 / B1 / 热）与 `bin/zxc-bootstrap` 冷态 `zray -> bin` Honest Floor 实测，持续向 100x 靶标推进；保持手工 `/goal` 模式与当前全部架构红线。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
