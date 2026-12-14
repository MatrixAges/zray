# 行为健康诊断

- **最新更新时间**：`2026-12-14 10:46`
- **当前状态**：**目标会话 `20f57593` 已完成 W392–W402（收口 `T-clean`、`H-C`、`H-B`、`H-L` 与 `[x] H-clean`，W402 `bin=12.99 MB / Segment __TEXT=13,406,570 B / wall=8.39s / max_rss=277MB`），当前正在推进 W403（`S2-rev` 第一波，开波约 46 分钟，已完成编译器直调双形态实现、`STAGE1_SMOKE=PASS` `9.67s / 279MB / 12.99MB` 与 7 包 `zxc lint`，正在修复 `effect_module_direct_test.zig` 最后 2 项夹具格式）。请勿回退 W403，但核查发现 2 项必须立即拦截与纠偏的跑偏风险：(1) 队列顺位逆转（(f)）：用户于 `10:31` 在 `4bc9b182` 明确拍板“整项 `H-barrel` 插队排在 `S2-rev` 之前交由 `/goal` 会话执行”并由 `4bc9b182` 于 `10:35` 更新工作区 `HANDOFF.md`/`todos_self_hosted.md`/`user_request.log`/`rules/代码规范.md` 与 `zx_barrel_lint_and_remediation_plan.md`，但 `20f57593` 于 `10:44` 生成的收口计划仍把下一步写成 `S2-rev Wave 2 next -> H-barrel`；(2) `zxc-bootstrap` 二进制余量耗尽与 E2E 缺口（(b)）：W403 新增 `__TEXT` `+10,709 B` 至 `13,417,279 B`，距 `13.00 MB` 页红线（`13,418,496 B`）仅余 `1,217 B`，紧接 `H-barrel-1`（向 `lint_facade` 新增 6 条规则）极易直接击穿红线，且 W398–W402 已连续 5 波未测 `calc.zx` / `boot_cold` 端到端 `zray -> bin`。**
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前无多余 worktree、无残留 `--serve`/孤儿 `zig` 进程、无未回收 Swarm worker，`REPO_RULES=PASS`，`AUDIT=PASS`）

## 1. 核查发现的既得成果与跑偏事实

1. **既得成果（健康，务必保留并干净收口 W403）**：
    - W392–W402 依次收口 `T-clean`、`H-C`（零注释门禁）、`H-B`（退役 `b"..."` 并晋升 `w397-stage3`）与 `H-L`（全仓核心包 `.zx <= 360L` 硬门禁，7 核心包默认 `zxc lint --no-comments` `exit=0`）。
    - `20f57593` 于 `09:59` 提交 W402 后，按当时 `HANDOFF.md` 第 1 顺位开启 `S2-rev` 第一波（W403），目前已实现向后兼容的双形态编译器直调支持、`smoke_stage1.py` 通过（`9.67s / 279MB / 12.99MB`）、`PROD_ZIG NET=+33`（单文件最大 `+26`）、全部改创 `.zx <= 345L` 且四类越界零新增。
2. **(f) 用户 `10:31` 插队指令尚未同步至 `20f57593` 收口计划，即将引发队列顺位逆转与脏工作区碰撞**：
    - `10:31`（会话 `4bc9b182`）用户拍板并写入 [docs/user_request.log](docs/user_request.log)：**`整项 H-barrel 插队排在 S2-rev 之前交由 /goal 会话执行`**。`4bc9b182` 于 `10:35` 已在工作区写好 [docs/zx_barrel_lint_and_remediation_plan.md](docs/zx_barrel_lint_and_remediation_plan.md)、修订 [docs/todos_self_hosted.md](docs/todos_self_hosted.md)、[rules/代码规范.md](rules/代码规范.md) 与 [docs/自举执行计划/HANDOFF.md](docs/自举执行计划/HANDOFF.md)。
    - `20f57593` 在 `10:44` 提交的计划 Step 5 仍打算将 `HANDOFF.md` 改写为 `S2-rev Wave 2 next -> H-barrel`，若不拦截将直接在 W403 后越序启动 `S2-rev` 第二波，违背用户最新插队指令；同时提交前必须保留并一并收口 `4bc9b182` 的 `H-barrel` 规划文档（严禁覆盖或回退）。
3. **(b) `zxc-bootstrap` `__TEXT` 仅余 `1,217 B` 裕度且连续 16 波缺端到端 `zray -> bin` 指标**：
    - W402 `Segment __TEXT=13,406,570 B` 原有约 `11.9 KB` 裕度，W403 增长 `+10,709 B` 至 `13,417,279 B`（`10:35` 一度触及 `13.01 MB` `STAGE1_SMOKE=FAIL`，经微调后压回 `13,620,416 B / 12.99 MB`），距下一 Mach-O 16KB 页跳变仅余 **`1,217 B`**。
    - `H-barrel-1` 需向 `packages/lint/src/imports/barrel/` 新增 6 条规则（直接链入 `zxc-bootstrap`），必须在落地时复用 `deep_relative` 扫描与精简 `lint_facade` / `compiler` `__TEXT`，否则必破 `13.00 MB` 红线。
    - 自 W386 起已连续 16 波未按标准字段录齐 `calc.zx` 与 `boot_cold` 端到端 `zray -> bin` 指标（期间仅 W397 记有 `Boot 79.90–81.57s / 1110.4–1110.6 MiB`，仍缺 `calc.zx`）；`.zig-cache` 当前合计约 `19.5 GB`（`1,378` 条过期条目）。

## 2. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确纠偏指令

1. **先完整收口 W403（`S2-rev` 第一波），严禁回退既有代码，亦严禁丢弃 `4bc9b182` 的 `H-barrel` 文档变更**：
    - W403 仅含编译器向后兼容直调与测试（不影响 `H-barrel` 且已完成 ~95%），继续修复 `effect_module_direct_test.zig` 剩余测试并完成 `test-state`、`test-state-runtime`、`ownership total=0`、Tier 2 三阶段不动点晋升 `w403-stage3`、`verify_tier1.py`、**`boot_cold` 与 `calc.zx`（冷/暖/热）端到端 `zray -> bin` 实测**。
    - 提交前将工作区 `4bc9b182` 已落盘的 `docs/zx_barrel_lint_and_remediation_plan.md`、`docs/todos_self_hosted.md`、`docs/user_request.log`、`rules/代码规范.md` 一并全量收口提交（绝不还原或删改）。
2. **立即修正 `HANDOFF.md` 队列顺位并在 W403 后立刻切入 `H-barrel-1`（禁止先做 `S2-rev` 第二波）**：
    - **W403 更新 `HANDOFF.md` 时，只更新 `Pinned Stage0`（`w403-stage3`）与 `Latest Completed Wave`（`wave-403.md`），`Next Queue` 必须保持 `1. H-barrel（H-barrel-1 立即开工）` 在最前、`2. S2-rev 第二波（紧接 [x] H-barrel 收口后） -> 3. S4 -> S5 -> S6` 在后**；严格遵守用户 `10:31` 插队定案。
    - W403 提交推送完成后，**下一波立即启动 `H-barrel-1`**（按 [docs/zx_barrel_lint_and_remediation_plan.md](docs/zx_barrel_lint_and_remediation_plan.md) 先建 6 条 `warning[barrel]` 规则 + 单测/CLI E2E + 3 个 `genz` 零环目录试点实测），全部 `H-barrel-1`–`5` 收口后再回接 `S2-rev` 第二波。
3. **死守 `<= 13.00 MB` 硬红线并清理过期缓存**：
    - 因 W403 后 `__TEXT` 仅余 `1,217 B` 裕度，`H-barrel-1` 必须复用现有导入头扫描与 `lint_facade` 逻辑（必要时顺手回收少量 `lint`/`compiler` 冗余代码页）确保 `smoke_stage1.py` 严格 `<= 12.99 MB`（`Segment __TEXT < 13,418,496 B`），严禁使用 `--allow-perf-regression`。
    - W403 全量构建与测试完毕、无活跃 `zig build` 进程时执行一次 `python3 scripts/clean_build_artifacts.py --apply` 释放过期缓存。
4. **保持手工 `/goal` 模式继续推进**：
    - `20f57593` 为手工开启的 `/goal` 会话，不适用 120m / 4 压缩 / 1200 步硬上限，严禁误停或调用 `relay_goal_session.py`。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
