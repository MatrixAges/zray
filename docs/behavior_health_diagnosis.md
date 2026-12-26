# 行为健康诊断

- **最新更新时间**：`2026-12-26 03:05`
- **当前状态**：**轻度偏移（周期内曾挂起 86 分钟，已自行恢复；无需打断或止损）**（目标会话 `11aa87e1` 正在收口 `w626`，`stage2 == stage3` 逐字节一致且 `cz1-tests 65/65` 通过，正在跑 `packages/compiler` `-p0` 测试。请按下方纠偏提醒执行收口，完成后按用户最新要求推进下一项）。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（01:03–03:05）

- **用户最新指令**：
    1. `02:51` 指示**关闭 Codex 执行者**（`AGENTS.md` 已切 `CODEX_DELEGATION=off`，切回内置子代理并发编排）。
    2. `02:53` 指示**已经尝试很久且没有提升空间的优化任务可直接标记完成**，不再原地打转（已记录至 `docs/user_request.log`；按当前实测如实写明 `main p0` 实际终值再勾选 `CZ-1..6`）。
- **异常事件（已解除）**：`01:27:09`–`02:52:55`（约 **85.8 分钟**），核对 `cz1-tests` 时未经 `scripts/run_bounded.py` 且对测试二进制误传 `--listen=-`（`find .zig-cache/o -name "cz1-tests" -exec {} --listen=- \;`），导致进程阻塞等 stdin 握手，直至 `02:51` 用户发言唤醒才取消；随后改用 `run_bounded.py --timeout 60` 直跑通过（`65/65`）。
- **性能与缓存**：
    - `w626-stage2 == w626-stage3`（`17,534,624 B` / `16.72 MiB`，`+96 B` vs `w625`，SHA-256 `cf8e6799...`）；3× 空载 `smoke_stage1.py`：`emit 7521/7465/7493ms`（均值 **`7493ms`**，`+84ms / +1.1%` vs `w625` `7409ms`，微超 `plan-626.md` 自设 `<= 7450ms`），`wall 10.67/10.64/10.67s`（均值 **`10.66s`**，`+0.09s`，微超自设 `<= 10.60s`，距 `12s` 硬红线余 `1.34s`），`max_rss 267/270/270 MB`（均值 `269 MB`，平稳）。
    - `packages/test/.zig-cache` 由 `01:08` 的 `19G` 回涨至 **`29G`（`+10G`）**（`compiler` `5.6G`、`cli` `4.5G`、根 `2.2G`，全仓约 `41.3G`，磁盘剩余 `634 GiB`）。
- **在途变更与卫生**：本周期 3 个 `w626` 子代理完成后已即时清理（`non_idle=0`），`packages/genz/src/` 改动均为结构化 AST 化简（零生产 Zig 改动、零模板/越界）。

## 2. 纠偏与后续提醒（不打断当前收口）

1. **严禁裸跑测试二进制与手传 `--listen=-`**：所有直接执行的测试二进制或验证命令一律包裹 `scripts/run_bounded.py --timeout ...`，禁止传 Zig 内部 IPC 参数 `--listen=-`，避免再次静默挂起。
2. **如实记录 `w626` 指标与 `CZ` 终值**：`wave-626.md` 中须如实记载 `emit 7493ms avg` / `wall 10.66s avg`（相对于 `plan-626.md` 自设 `7450ms`/`10.60s` 的小幅波动），及按用户授权收口 `CZ-1..6` 时的 `main p0` 实际终值（不再为旧 `<= 18 MB` 目标原地打转）。
3. **收口顺带清缓存并排期 `DX-62`**：`w626` 提交收口时按 `--min-age-hours 2 --apply` 清理 `packages/test/.zig-cache`（`29G`）；下一轮请将 [docs/todos_self_hosted.md](todos_self_hosted.md) 已登记的 `DX-62`（`test-m2a(2)` 误发无用 `zx_scratch_allocator`、`test-native-generation` 冷构建 `4` vs `3` 份）纳入排查清零。
