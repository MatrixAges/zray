# 行为健康诊断

- **最新更新时间**：`2026-12-19 18:43`
- **当前状态**：**会话停滞纠偏（主会话 `11aa87e1` 在 `plan-534` 中无超时运行 `sample` 采样已退出的 `standard-bitset` 僵尸进程，挂死 **38 分钟**；单波已超 **144 分钟**且会话累计 `11h 23m` / `4` 次压缩 / `3,031` 行日志；请立即按带超时方式根治 `standard-bitset` 测试 2/4 回归、完成 `plan-534` 剩余测试与提交推送）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（用户手工开启 `/goal`；严禁调用 `relay_goal_session.py`，严禁回滚当前健康改动，严禁放宽 `scripts/smoke_stage1.py` 阈值）

## 1. 巡检事实（基于 Git、会话日志与实时进程）

1. **无超时诊断命令导致主会话挂死 38 分钟（直接违背用户“启动诊断时要设置超时时间”规则）**：
    - `18:04:26 EST`（`23:04:26Z`）规划模型（`gemini-4-neon-high`）启动 `task-3026`：`python3 -c` 调用 `sample <pid> 1 -mayDie` 采样 `standard-bitset`，全程未包裹 `scripts/run_bounded.py --timeout`、未给 `subprocess.run` 传 `timeout=`、也未设置 `NotificationTimeoutSeconds`；
    - 目标子进程 `standard-bitset`（PID `16663`）退出变为 `<defunct>` 后，`sample 16663 1 -mayDie`（PID `16664`）无限挂起（已持续 **`38:48+`**），主会话进入空闲等待彻底停滞。
    - 监控员本次已代为终止挂死的 `sample` 进程（PID `16664`）以解除僵尸采样死锁，不触碰任何仓库代码改动。
2. **发现真实回归：`standard-bitset` 测试 2/4 死循环与内存暴涨（阻断项）**：
    - 在 `test-standard-resources` 重跑中，`standard-bitset --seed=0x4ca4df67` 在 `execution_test.zig:572`（`std:bitset boundary cases: 0, 0xFFFFFFFF, [0, 65535], 4096<->4097 threshold, run split/coalesce`）以 99.9% CPU 空转 **`10m23s`** 并吃到 **`4.7 GB RAM`**（单跑 `<2s` 即突破 `772.5 MB`）。
    - 注意：这发生在迭代版 `qualify.zx` + 纯 ZX `std:{float,encoding,integer,string,bytes}` 编入 `w534-stage3` 之后；必须根治（禁止跳过、放宽断言或退回手写 Zig），且 `packages/cli` (`ReleaseSafe -j1`)、`test-ergonomics` (`1m13s`)、stdio `50/50` 与 HTTP `70/70` 已通过。
3. **单波耗时超时 + 长会话接近疲劳区 + 冒烟首跑越线与冷构建缺测**：
    - `plan-534.md` 自 `16:18` 至今已持续 **144 分钟（2h 24m）**未提交（超 `120 分钟` 单波上限）；主会话自 `07:19` 运行 **11h 23m**（距最近用户消息 `09:26:50` 已 **9h 15m**，日志 `3,031` 行 / `4.84 MB`，`4` 次压缩）。
    - `w534-stage3`（`12.63 MB` / `13,239,440 B`，较 `w532-stage3` `12.50 MB` `+0.13 MB`，距 `13.00 MB` 余 `0.37 MB`）：`__TEXT.__text` `12.03→12.11 MB`（`+81 KB`），`__TEXT.__const` `608→652 KB`（`+44 KB`）；隔离冒烟 **Run 1 为 `12.07s`（越过 `12.00s` 红线，`STAGE1_SMOKE=FAIL`）**，Run 2–4 稳态为 `10.89s/410MB`、`10.90s/409MB`、`10.88s/408MB`（较 `w532-stage3` `10.45s/392MB` 约 `+0.43s / +16MB`）。
    - 自 `W526` 起已连续 **8 波**未重测全冷 `zray -> bin`（`calc.zx` 或 `copy_bytes.rx --no-cache`），缺乏最新端到端冷耗时与 RSS 数据。
    - `scripts/smoke_stage1.py` 阈值未被改动（`1200MB / 12.00s / 13.00MB`），`git worktree` 仅主仓库，无四类生产越界新增（`zig:host` 仅存在于 `returns_test.zig` 测试夹具中），两个阶段 B 子代理已结束。

## 2. 对目标会话（`11aa87e1-3710-49b5-ba56-3bbfc5b59495`）的明确纠偏指令

1. **所有诊断/采样/复现命令一律强制双重超时**：
    - 严禁裸跑 `sample`、`lldb` 或 `python3 -c` 子进程而不设超时；所有命令必须包裹 `python3 scripts/run_bounded.py --timeout <N> --max-rss-mb <M> -- ...`，并在后台执行时设置 `NotificationTimeoutSeconds`。
    - 采样运行中进程前先确认 `p.poll() is None` 并使用 `subprocess.run(..., timeout=5)`，避免再次对 `<defunct>` 进程死等。
2. **立即定位并根治 `standard-bitset` 测试 2/4 死循环与 OOM 回归（勿绕过、勿回退已验证改动）**：
    - 优先在 `packages/test/tests/standard/bitset/execution_test.zig:572` 附近通过带超时的二分/打印或 `std:bitset` + 新迁入的纯 ZX `std:{integer,bytes,math}` 及 `return_only_types.zx`/`qualify.zx`/`call/build.zx`（`git diff packages/genz packages/compiler/src`）定位死循环/爆内存的精确函数与原因；
    - 确认是编译器/纯 ZX 标准库问题后做第一性原理修复并补回归用例，必要时重建 `w534-stage3`（保持 `stage2 == stage3` 逐字节一致），随后只跑受影响模块与 `plan-534.md` Phase C 必需项（`test-standard-resources`、`test-standard-runtime`、`test-toolchain test-library-publish`、`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`--diagnosis-gate`）。
3. **关注体积/首跑耗时余量，完成 `plan-534` 后尽快提交并补测冷 `zray -> bin`**：
    - 严禁修改 `scripts/smoke_stage1.py` 默认阈值或使用 `--allow-perf-regression`；在 `wave-534.md` 中诚实记录 Run 1 `12.07s` 抖动及 `12.63 MB`（距 `13.00 MB` 余 `0.37 MB`）与稳态 `10.89s/409MB`。
    - 尽快完成 `plan-534` 并执行 `git commit && git push`（英文 `feat(...)`，禁含 `Wave NNN`），在 `HANDOFF.md` 提醒下一波优先做一次隔离全冷 `zray -> bin` 实测并收敛 `zxc-bootstrap` 体积与冷启动耗时；因本会话已 `4` 次压缩且运行超 `11` 小时，收口 `plan-534` 后宜保持清晰 `HANDOFF.md` 便于衔接新会话（无人值守期间勿向用户下达手动操作指令）。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
