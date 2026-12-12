# 行为健康诊断

- **最新更新时间**：`2026-12-12 06:45`
- **当前状态**：**目标会话 `db2b3f09` 代码与需求方向完全对齐（W346 `fe6942a8e` 已交付 G1a，W347 正按用户 `05:29` / `06:02` 最新定案推进 `function ...: Seq<T>` / `yield ...expr` 切换与 G1b 推式融合且核心 Tier 1 已过），请继续完成 W347 切勿停机或回退；存在 3 项须在本波收口时立即纠正的跑偏：(1) W346 提交直接夹带了 `04:45` 版诊断文件却未读取执行，导致 `docs/perf_rss_100x_diagnosis.md` 第五节连续 8 波（W339–W346）断更，本周期看板仍退回 W338（(b)/(f)）；(2) 未在 W346 后清缓存，`.zig-cache` 过期项由 ~9 万翻倍至约 17.6 万条（(d)）；(3) W347 `zxc-bootstrap` 体积单波跳涨 +0.23 MB 至 `12.11 MB`（距 `13.00 MB` 红线仅余 `0.89 MB`）且距上次端到端 `zray -> bin` 已隔 11 波（(b)/(e)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前正等待后台测试 `task-78855` 完成后修复 `complete.zx:75` 告警并收口 W347 G1b；无多余 git worktree、无残留 `--serve` 进程、无未清理 Swarm worker）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保留并继续）**：
    - **严格响应用户最新需求改向**：W346（`fe6942a8e`，`05:17`）完成 G1a 基础与 `smoke`（`10.22s / 252MB / 11.88MB`）；用户 `05:29` 拍板取消 `function*`/`yield*` 改用普通 `function ...: Seq<T>` / `yield ...expr`、`06:02` 增补 4 类重构场景与分阶段 lint 策略后，`db2b3f09` 即时切换文法与推进 G1b 推式融合（保留了用户对三份文档的更新），核心 `verify_tier1.py`（含 `smoke 10.76s / 256MB / 12.11MB`、`compiler test`、`pkgs`、`cli`、`store_paths_test 16/16`、`watch_test 1/1`）与 `test_repo_rules.py`（`26/26 OK`）均已通过。
    - **红线与边界保持干净**：W347 编译器/生成器源码保持 `PROD_ZIG +0/-0`，无四类越界新增，也未提前将生成器候选 lint 接入常规 `zxc lint`。
2. **(b)/(f) `04:45` 行为健康诊断被无视并误提交，`perf_rss_100x_diagnosis.md` 第五节连续 8 波（W339–W346）断更**：
    - `db2b3f09` 在 `05:17` 提交 `fe6942a8e` 时一并提交了 `AGENTS.md` 与 `docs/behavior_health_diagnosis.md`，但未读取并执行其中的补写与清缓存指令；
    - [docs/perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节至今仍停在 **Wave 338**（`02:51`），`insert.ts`（`parse_docs.ts` `WAVE_ROW_RE`）仍无法抓取本周期全部实际推进的波次。
3. **(d) `.zig-cache` 过期缓存翻倍积压至 ~17.6 万条**：
    - `clean_build_artifacts.py` 当前扫出约 **175,905** 条过期项（`packages/test/.zig-cache/z` 118,829、`packages/cli/.zig-cache/z` 46,744、`packages/compiler/.zig-cache/z` 3,719、`packages/pkgs/.zig-cache/z` 2,990 等），仅只读扫描即耗时约 13 秒。
4. **(b)/(e) 产物体积余量收窄至 `0.89 MB`（`12.11 / 13.00 MB`），长期未跑端到端 `zray -> bin` 且遗留 2 项基线红灯**：
    - 自 W336（`11.82 MB / 247 MB`）以来，`smoke` 指标逐步抬升至 W347 **`10.76s / 256MB / 12.11MB`**（单波 `+0.23 MB`）；已连续 11 波未测 `calc.zx` 与 `bin/zxc-bootstrap` 端到端冷热 `zray -> bin`；
    - W346 文档续记 `test-rx-task-output` 2 项既有失败（追溯自 `2620ea2cb`），需防止长期挂账失治。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **继续完成 W347 G1b 收口（严禁停机或回退）**：
    - 待 `task-78855` 完成后修复 `complete.zx:75` 唯一 nested spread lint 告警并复验相关测试；继续守住 `stage0` 晋升前自举源码零使用生成器语法、且暂不把生成器候选规则接入常规 `zxc lint` 的边界。
2. **W347 提交前必须一次性补全 `docs/perf_rss_100x_diagnosis.md` 第五节 W339–W347**：
    - 严格按 `parse_docs.ts` `WAVE_ROW_RE` 格式（`| **Wave NNN**（...） | ... |`，首列括号内**禁止嵌套中文括号**）将 **Wave 339–346** 与本次 **Wave 347** 实测行补全写入 [docs/perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节；后续每一波提交前固定同步更新第五节。
3. **W347 全部测试与构建退出后立即清理过期缓存**：
    - 确认无活跃 `zig` 进程后运行 `python3 scripts/clean_build_artifacts.py --apply`（保留 `.zig-cache/.cleanup-keep` 中的 `w336-stage3`），清掉约 17.6 万条过期项。
4. **控制 `13.00 MB` 体积红线并在 G1 Tier 2 晋升波补齐端到端 `zray -> bin` 与遗留回归清理**：
    - W347 收口与紧随其后的 G1 合并 Tier 2 晋升波严控代码体积（当前 `12.11 MB` 距 `13.00 MB` 仅余 `0.89 MB`），同步实测 `calc.zx`（全冷 / B1 / 热）与冷态 `bin/zxc-bootstrap` `zray -> bin` Honest Floor，并安排清理 `2620ea2cb` 遗留的 `test-rx-task-output` 2 项红灯；保持手工 `/goal` 模式与全部架构红线。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
