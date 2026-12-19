# 行为健康诊断

- **最新更新时间**：`2026-12-18 22:45`
- **当前状态**：**局部纠偏（`ST-10b` 主线正常勿回滚，但无超时直跑 `lldb` 导致诊断进程挂起与遗留孤儿 `debugserver`，已清理以唤醒会话；请立即改为 `run_bounded.py --timeout` 或静态/插桩排查并继续推进）**
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工开启 `/goal`，严禁调用 `relay_goal_session.py`，严禁回滚 `ST-7..ST-10a` 或当前 `ST-10b` 工作区改动）

## 1. 巡检事实（基于 Git、会话日志与实时进程）

1. **主线推进与质量正常（继续推进，勿回滚）**：
    - 近 3 小时已连续完成并提交 `ST-7`（`b2293e2e6`，词法器 `1.661 GB/s`，`102.67%`）、`ST-8a/8b`（`a6254b380` / `95c5e1538`，`std:csv` `94.17%–197.99%`）、`ST-9a/9b`（`83f98d681` / `19ef2c2cd`，`CRoaring` + `std:bitset` + `genz` 64B 缓存行对齐，`101.35%–189.03%`）及 `ST-10a`（`c3d6b75b5`，`zsimd.deflate` CRC-32 `60.1x` / Adler-32 `8.07x` / Inflate `2.43x–2.64x` / Deflate L6 `1.35x–2.07x`）；
    - 当前按 [plan-521.md](自举执行计划/plans/plan-521.md) 推进 `ST-10b`（纯 RX/ZX `std:compress`，工作区未提交 `.zx` 共 6,734 行，零越界写法，子代理用完即 `kill`）。
2. **违规无超时调用 `lldb` 导致当前会话完全挂起（直接阻断）**：
    - `22:37:51` 调用 `python3 -c 'subprocess.run(["lldb", ...], timeout=15)'` 超时后未回收进程组，遗留 PPID=1 的孤儿 `debugserver`（PID `10732`，已滞留 6m+）；
    - `22:39:12` 再次直跑无超时 `lldb --batch -o 'run "zlib"' -o 'bt' packages/test/.zig-cache/o/44082b22b9407b186fdfdb5f163c3000/compress-app`（`task-65903`，未包 `scripts/run_bounded.py --timeout` 也未设 `NotificationTimeoutSeconds`），导致 `zsh`(PID `10789`) → `lldb`(PID `10791`, `S+`, `0.15s` CPU) → `compress-app`(PID `10794`, `T`) + `debugserver`(PID `10795`) **完全挂起超 5 分钟**，主会话停留在“等待 `lldb` 打印崩溃调用栈”；
    - 直接违反 [docs/user_request.log](user_request.log) 第 310 行（`启动诊断时要设置超时时间，避免卡住了你不知道`）及 [HANDOFF.md](自举执行计划/HANDOFF.md)（`所有诊断/调试命令强制 run_bounded.py --timeout 双重超时`）。
3. **两项非阻断提醒**：
    - **模型配置提醒**：[docs/user_request.log](user_request.log) 第 312 行要求子代理与执行者模型切换为 `helium high`；当前 `20f57593` 及近期 `Model="inherit"` 子代理（`9ed9ca29` / `fb58e889` / `fd21de78`）仍绑定在旧会话的 `gemini-4-hydrogen-high`（无法由会话自行热切，仅作记录提醒）。
    - **文档状态小滞后**：[docs/todos_self_hosted.md](todos_self_hosted.md) 总览表第 81 行 `CT-1..3` 仍显示 `[ ]`，但明细第 155–158 行已全部 `[x]`，收口 `ST-10b` 时请顺带同步。

## 2. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确纠偏指令

1. **禁止再次无超时直跑 `lldb` 或裸诊断命令**：
    - 本次巡检已代为终止挂起的 `lldb`/`compress-app` 与孤儿 `debugserver`（PID `10732` / `10789` / `10791` / `10794` / `10795`）以解除死锁；
    - 后续任何 `lldb`、`atos`、崩溃复现或诊断脚本，**一律强制走 `python3 scripts/run_bounded.py --timeout <秒>` 并显式配置 `NotificationTimeoutSeconds`**；若 macOS `lldb --batch` 在该环境继续挂起，直接改用 `xcrun atos` / 阅读生成的 `.zig` 代码 / 最小复现单测定位 `compress-app zlib` 的 `reached unreachable code` panic，严禁重复试跑裸 `lldb`。
2. **保留工作区并继续按 [plan-521.md](自举执行计划/plans/plan-521.md) 完成 `ST-10b`**：
    - 不要回滚已完成的 `std:simd`、`packages/std/src/compress/**` 与 `packages/test/tests/standard/compress/**` 改动；修完解压 panic 后按计划完成 `test-standard-compress`、隔离基准 `bench-st10-compress`（相对同机 `zsimd.deflate` `>= 94%`）及 scoped 验收；
    - 提交前顺带把 [docs/todos_self_hosted.md](todos_self_hosted.md) 总览表第 81 行 `CT-1..3` 同步为 `[x]`。
3. **清理完本轮诊断后若涉及编译器/生成物变更，注意补测 `smoke`**：
    - 当前 `w515-stage1` 仍为最新编译器冒烟基线（`11.43s / 323MB / 12.51MB`）；若后续 `ST-11` / `ST-12` 改动 `compiler` 或 `genz`，提交前按规跑隔离 `smoke_stage1.py`（不得调宽 `1200MB/12s/13MB` 或使用 `--allow-perf-regression`）。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
