# 行为健康诊断

- **最新更新时间**：`2026-12-19 08:43`
- **当前状态**：**会话停滞纠偏（Wave 525 Round 1 验收已全过、87 个暂存文件健康勿回滚，但主会话 `11aa87e1` 挂起等待 3 个已中断的 Wave 526 调研子任务已达 66 分钟；请立即清理中断子任务、先提交推送 Wave 525，再收敛体积余量并推进 Wave 526）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（用户手工开启 `/goal`，已接棒已停机的旧会话 `20f57593`；严禁调用 `relay_goal_session.py`，严禁回滚当前已暂存的 Wave 525 改动）

## 1. 巡检事实（基于 Git、会话日志与实时进程）

1. **Wave 525 Round 1 已完成验收并暂存，但未提交推送（阻断级停滞）**：
    - `11aa87e1`（`07:19` 启动，执行模型 `gemini-helium-high`，0 次压缩）已按 [plan-525.md](自举执行计划/plans/plan-525.md) 跑通 `pkgs` / `compiler` / `cli` 构建、包级测试、`compiler test`、格式化、`zxc lint`、`REPO_RULES=PASS`、全仓未引用检查（`manifests=7 files=0 exports=0`，`13362/13373`）、隔离 `smoke_stage1.py` 及 `audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`，`PROD_ZIG -150`，`EFF_RX_ZX +3528`，`prod_add=+5438`，`new_files=48`，`GOV` 全部 `+0`）；
    - `07:34:25` 触发 `[plan review due]` 后，规划模型（`gemini-4-neon-xhigh`）未先执行 `git commit && git push`，而是于 `07:35:07` 并发派发 3 个 Wave 526 只读调研子任务（`0eda6599`、`bb8d29e0`、`707161a2`）并挂起等待；
    - `07:40:20–07:40:29` 三个子任务同时停止进入空闲（`707161a2` 出现 `task-160 was canceled`），均未向主会话回发消息，导致 `11aa87e1` 停滞 **66 分钟**，87 个已验收暂存文件滞留未提交。
    - 进程与环境卫生正常（无额外 `git worktree`，无残留 `--serve` / `zig` / `lldb` / `debugserver` 进程；旧会话 `20f57593` 已于 `07:18` 空闲停机，无并发冲突）。
2. **`zxc-bootstrap` 体积与冒烟耗时逼近硬红线（高风险）**：
    - `smoke_stage1.py` 默认阈值未放宽（`1200MB / 12.00s / 13.00MB`）；
    - 当前 `stage1` `zxc-bootstrap` 升至 **`12.87 MB`**（较 `w524` `12.67 MB` `+0.20 MB`，较 `w500-stage3` `12.20 MB` `+0.67 MB`；`__TEXT.__const` `670 KB → 858 KB`、`__TEXT.__text` `11.64 MB → 12.09 MB`），距 `13.00 MB` 仅余 **`0.13 MB`**；
    - 隔离冒烟首跑 `wall=12.31s` 越线，紧接重跑 `11.84s`（`max_rss=417MB`）距 `12.00s` 仅余 **`0.16s`**；且已连续 **17 波**未重测全冷 `zray -> bin`。
3. **两项准确性与模型一致性提醒**：
    - `11aa87e1` 在规划模式（`gemini-4-neon-xhigh`）中以 `Model="inherit"` 派发了 3 个只读调研子任务，导致它们继承 `neon-xhigh` 而非用户要求的 `helium high`（退出规划模式后在执行态派发即可正常继承 `gemini-helium-high`）；
    - `docs/todos_self_hosted.md` 已勾选 `[x] SH1-A` / `[x] SH1-B`，但磁盘上仍保留 `packages/pkgs/src/root.zig`（`193L`，净 `+23`）、`packages/lint/src/root.zig`（`40L`，净 `+11`）及 `packages/lint/src/source.zig`（`301L`，净 `-58`）；后续应在条目文案或 `plan-526.md` 中诚实标注薄宿主保留边界，勿误写为“业务 `.zig` 已物理删空”。

## 2. 对目标会话（`11aa87e1-3710-49b5-ba56-3bbfc5b59495`）的明确纠偏指令

1. **立即清理 3 个已中断的调研子任务**：
    - 调用 `manage_subagents(Action="kill", ConversationIds=["0eda6599-fe85-4bef-8f4b-e56e7094ec72", "bb8d29e0-c8ea-4f46-9221-5b7bf69c722e", "707161a2-07e7-4699-b331-2e4627ab2a16"])`，不要继续等待它们的回复。
2. **优先提交推送已验收的 Wave 525 Round 1（勿回滚）**：
    - 确认 `git status --short` 中除已暂存的 87 个文件外是否包含本次巡检生成的 `artifacts/metrics/perf-analysis/history/*.html`、`docs/behavior_health_diagnosis.md` 与 `AGENTS.md` 日期变更；按全量收口原则核对范围后立即执行 `git commit`（英文 `feat(...)`，禁含 `Wave NNN`）并 `git push`，落袋 Wave 525 成果。
    - 严禁带病放宽 `scripts/smoke_stage1.py` 阈值或使用 `--allow-perf-regression`。
3. **新建 `plan-526.md` 时优先零体积膨胀轨道 + 体积瘦身并补测冷构建**：
    - 先优先推进对 `zxc-bootstrap` 零体积增量或负增长的轨道（如 `packages/cli` 自举 `SH5-2`/`SH5-3`、`genz`/`backends` 冗余消除与 `__TEXT.__const` 排查：为何新增常量段从 `670KB` 升至 `858KB`），确保 `bin` 拉回 `<= 12.6MB`、`wall` 留足安全余量，并视机会补测一次全冷 `zray -> bin`（`calc.zx` 与 `zxc-bootstrap`）。
    - 派发子代理统一在执行阶段（`gemini-helium-high`）使用 `Model="inherit"`、`Workspace="inherit"`，严禁子代理运行 `zig build` 或无路径 `zxc format --write`；所有诊断/构建命令继续强制 `run_bounded.py --timeout`。
    - 后续核对并修正 `docs/todos_self_hosted.md` 中 `SH1-A`/`SH1-B` 的剩余宿主文件说明，避免与“清零/物理删空”描述不符。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
