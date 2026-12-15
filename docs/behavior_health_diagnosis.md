# 行为健康诊断

- **最新更新时间**：`2026-12-15 10:46`
- **当前状态**：**目标会话 `20f57593` 已完成 W428（`S5b-2`：`createListener` / `<Emit>` / `useEmit`）并正推进 W429（`S5c`：`useRequest` / `useSignal` / `useDeadline`，开波约 53 分钟，当前正在编译 `packages/cli`）。请勿回退 W429 已有改动，但巡检核查发现 3 项必须立即拦截与纠偏的跑偏事实：(1) W428 漏跑 `bootstrap-stage` 且 W429 正在重复同一遗漏（(b)/(d)）：`packages/compiler/build.zig` 默认 `zig build` 仅安装 `libzxc_compiler.a`，不重建 `packages/compiler/zig-out/bin/zxc-bootstrap`；W428（`S5b-2`）新增 `PROD_ZIG +1,497L`（`listeners.zig` `949L`）与 `EFF_RX_ZX +2,517L` 后仅跑了 `zig build` 与 `verify_tier1.py --skip-core`，导致硬盘 `zxc-bootstrap` 仍停留在 `12-15 07:19` 的 W427 产物（`13,324,944 B` / `12.71 MB` / `__TEXT=13,110,536 B`），`wave-428.md` 误记了 W427 体积与冒烟数据，且 W429 于 `10:40` 再次仅跑 `zig build` 未带 `bootstrap-stage`；W427 `__TEXT` 距 `13,418,496 B`（`13.00 MB` 页上限）仅余 `307,960 B`（~301 KB），叠加 W428 与 W429（已增 `PROD_ZIG +482L`）后当前真实 `zxc-bootstrap` 体积与红线尚未验证；(2) 双会话同仓并行存在工作区提交与 CPU 竞争风险（(a)/(f)）：用户交互会话 `9b4555ba` 当前正在本仓执行 HTTP 压测（`run_bench.py --suite large`）且持有未提交的 `skills/http-gateway-benchmark/` 修改，若 `20f57593` 在 W429 收口直接 `git add -A` 将误吞或冲突对方在途改动，并发跑 `smoke_stage1.py` 也会受 `oha`/`wrk` 抢核干扰；(3) Zig 增量累计偏高与 `zray -> bin` 指标缺口（(b)）：W424–W429 六波累计净增 Zig `3,377` 行，且 `wave-424`–`428` 因 `BIN=13,324,944 B` 写法致看板解析失败，`calc.zx` 与冷自举已连续 42 波未录实测。**
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；并行用户会话 `9b4555ba-ff43-4c9f-8df3-e454388b3cfc` 正按用户 `10:32`/`10:35` 最新指令推进 HTTP 网关同口径基准与跨平台 I/O 方案，严禁打断或还原其工作）

## 1. 核查发现的既得成果与跑偏事实

1. **既得成果（健康，务必保留并继续收口 `S5c`）**：
    - `20f57593` 依次完成 W424–W428（收口 `[x] S4`、完成 `S5a` 与 `S5b-1/2`、`test-state` `114/114`、`test-state-runtime` `31/31`、`test-gateway` `9/9 + 90/90`），当前按 [HANDOFF.md](自举执行计划/HANDOFF.md) 第 1 顺位推进 `S5c`（`useRequest` / `useSignal` / `useDeadline` 与网关路由超时），无编译器错误死循环、无多余 worktree、无 `--serve` 泄漏、无四类越界新增。
2. **(b)/(d) W428 漏建 `bootstrap-stage` 致复用 W427 过期 `zxc-bootstrap`，W429 正在重复该遗漏**：
    - 实测核对：`packages/compiler/zig-out/bin/zxc-bootstrap` 修改时间为 `12-15 07:19`（W427 构建），`13,324,944 B` / `__TEXT=13,110,536 B` 与 `wave-427.md` 完全一致；W428（`07:34–09:52`）及 W429（`10:40`）均只调用 `cd packages/compiler && zig build ...`（由 [packages/compiler/build.zig](../packages/compiler/build.zig#L149-L194) 确认该默认步骤仅安装 `libzxc_compiler.a`），且 W428 验收使用了 `verify_tier1.py --skip-core`。
    - 由于 W427 `__TEXT` 距 `13,418,496 B` 页上限仅余 `307,960 B`，而 W428 新增 `PROD_ZIG +1,497L`（`listeners.zig` `949L`）+ `EFF_RX_ZX +2,517L`、W429 已增 `PROD_ZIG +482L`（`request_context.zig` `332L`），必须立即重建真实 `stage1` `zxc-bootstrap` 才能确认未击穿 `13.00 MB` 与 `12s / 1200MB` 红线。
3. **(a)/(f) 与用户交互会话 `9b4555ba` 共用工作区存在 `git add -A` 与压测抢核冲突风险**：
    - `9b4555ba` 正按用户 `09:07`–`10:35` 指令修改 [skills/http-gateway-benchmark/](../skills/http-gateway-benchmark/)（`SKILL.md`、`methodology.md`、`run_bench.py`）并运行大负载 `oha`/`wrk` 压测，本巡检期间（`10:46`）与 `20f57593` 的 `packages/cli` 构建同时占用多核。
    - 若 `20f57593` 沿用 W428 的 `git add -A` 提交习惯，会直接把 `9b4555ba` 在途的 `skills/http-gateway-benchmark/` 变更一并吞入或破坏，亦会污染 `smoke_stage1.py` 墙钟读数。
4. **(b) 近期 Zig 增量累计偏高、`wave-*.md` 体积格式缺失与 42 波 `zray -> bin` 缺口**：
    - W424–W429 六波累计净增 Zig `3,377` 行（其中 `listeners.zig` 949 行、`effect_hooks.zig` 507 行、`request_context.zig` 332 行）；`wave-424`–`428` 因将 `BIN=13,324,944 B` 写在 `12.71 MB` 前面导致看板脚本无法解析体积；`calc.zx` 与冷自举 `boot_cold` 自 W386 起已连续 42 波未记录实测。

## 2. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确纠偏指令

1. **保留并完成 W429（`S5c`），但提交前必须重建并实测真实 `bootstrap-stage`（禁止 `--skip-core` 替代）**：
    - 严禁只跑默认 `cd packages/compiler && zig build`；必须显式运行 `cd packages/compiler && zig build bootstrap-stage -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../../.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap`（或直接跑完整 `python3 scripts/verify_tier1.py`，不要传 `--skip-core`）。
    - 核查新生成 `packages/compiler/zig-out/bin/zxc-bootstrap` 时间戳已更新、严格满足 `<= 13.00 MB` 与 `Segment __TEXT < 13,418,496 B`，并在确认 CPU 空闲时通过 `smoke_stage1.py --timeout 30`（严禁使用 `--allow-perf-regression`）。若真实 `zxc-bootstrap` 已破 `13.00 MB` 或性能/RSS 红线（或 `max_rss` 相对 `330–333 MB` 继续显著上涨），必须先瘦身或拆分代码再提交。
2. **严格隔离并行用户会话 `9b4555ba` 的工作区文件与压测时段**：
    - **禁止修改、还原或用 `git add -A` 顺带提交 `skills/http-gateway-benchmark/`**；W429 提交前须按实际修改路径显式 `git add` 自身 `S5c` 改动，不夹带 `9b4555ba` 在途文件，亦不干扰其跨平台 HTTP 基准任务。
    - 运行 `smoke_stage1.py` 及关键计时验收前，先用 `pgrep -fl 'oha|wrk|run_bench'` 确认 `9b4555ba` 当前轮压测已结束、CPU 空闲后再测。
3. **修复波次体积写法、在 `S6` 补齐 `zray -> bin` 实测并控制后续 Zig 增量**：
    - 从 `wave-429.md` 起在指标行明确写 `bin=XX.XX MB`（如 `bin=12.71 MB (13,324,944 B)`）以确保看板脚本正常解析。
    - `S5c` 全绿并勾选 `[x] S5` 后，按 [HANDOFF.md](自举执行计划/HANDOFF.md) 顺位推进 `S6`（一次性迁移存量 `.store.rx` / `$store` / `setter` 并执行 Tier 2 三阶段晋升），在 `S6` 实测并完整记录 `calc.zx`（冷/暖/热）与 `boot_cold` 端到端指标；后续 `CLI-brocli` 与 `SH-0..6` 严守优先纯 RX/ZX 原则，消化已累积的新增 `.zig`。
4. **保持手工 `/goal` 模式继续推进**：
    - `20f57593` 为用户手动开启的 `/goal` 会话，不适用 120m / 4 压缩 / 1200 步硬上限，严禁停止或调用 `relay_goal_session.py`，全程无人值守，严禁向用户下达手动操作要求。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
