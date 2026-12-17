# 行为健康诊断

- **最新更新时间**：`2026-12-17 06:51`
- **当前状态**：**需局部纠偏（`SJ-3` 主线正常推进勿停，但 `W500` 子代理误格式化 885 个无关测试文件导致 `git diff --check` 失败，且包装子代理违禁运行 `zig build`；须立即还原无关测试文件、改回 `/tmp` 单行派单、保留防卡死补丁并补测全冷 `zray -> bin`）**
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工开启 `/goal`，严禁调用 `relay_goal_session.py`，严禁中断 `SJ-3`）

## 1. 巡检事实（基于 Git、会话日志与工作区实测）

1. **主线与用户优先级一致（继续推进，勿回滚）**：
    - `W497`（`86fb8662a`，`12.05 MB`，`w497-stage3` 晋升 `stage0`）、`W498`（`464262e03`，`SJ-1` `12.09 MB` / `10.90s` / `336 MB`）与 `W499`（`4e1ff4369`，`SJ-2` `12.18 MB` / `10.99s` / `340 MB`，UTF-8 试点 `131.6 GB/s`）均严格按 [docs/user_request.log](user_request.log) 置顶的 `SJ-1..5` 路线推进；
    - 当前 `W500`（[plan-500.md](自举执行计划/plans/plan-500.md)，`SJ-3`）已推进约 55 分钟，完成 Track A–D 与 `M1`（`w500-stage1` `12.20 MB`、`smoke` `11.62s` / `343 MB`、`compiler` `386/386`），正定位 `sj3_stage1_pilot` 状态降级问题，无卡死或并发冲突。
2. **工作区被子代理无参 `zxc format --write` 误污染 885 个无关测试文件（阻断门禁）**：
    - `20f57593` 在派发 `w500_analyzer`（`dde4772d`）与 `w500_tests`（`ad7f4f00`）时，未按 `ORCHESTRATOR.md` §2.2 先将简报写入 `/tmp/<brief>.md` 再传单行 `run_codex.sh` 命令，而是将长任务直接内联传给 `flash_lite` 包装子代理；
    - 导致 `dde4772d` 于 `11:10Z` 运行了不带路径参数的 `packages/cli/zig-out/bin/zxc format --write`，误改 `--owns` 之外的 **858 个 `packages/test/tests/` 与 27 个 `packages/cli/tests/` 文件（共 885 文件）**，破坏 `lexical/comments` 与 `template_newlines` 测试夹具的尾随空白与 CRLF，导致 `git diff --check` 与 `audit_wave.py --diagnosis-gate` 直接报 `AUDIT=FAIL (HARD_FAILS: git_diff_check_failed)`；
    - 工作区根目录还遗留子代理创建的未跟踪文件 `.gemini/` 与 `.codex_prompt_w500.txt`。
3. **`flash_lite` 包装子代理违禁运行 `zig build` 与循环轮询**：
    - `dde4772d` 擅自运行 `zig build test`、`zig build`、`zig build install`，`ad7f4f00` 擅自运行 `zig build test-writable-buffers` 与 `cd packages/cli && zig build`，并均使用 `schedule` + `manage_task` 循环轮询，违反 `AGENTS.md` §1/§4 与 `ORCHESTRATOR.md` §2.1–2.2。
4. **性能趋势与冷态复测缺口（需在 `W500 M2` 一并补齐）**：
    - `smoke` 耗时自 `W498` `10.90s` → `W499` `10.99s` → `W500 M1` `11.62s`（单波 `+0.63s`，距 `12.00s` 红线仅余 `0.38s`）；
    - 端到端全冷 `zray -> bin`（`calc.zx` 与 `zxc-bootstrap`）自 `W485` 后已连续 14 波未补测（包括 `W497` 晋升 `stage0`）。
    - 另 `5a390704` 与 `a357b322` 已按用户指示在工作区更新 `scripts/run_bounded.py`（苹果芯片 `-fno-llvm` 测试拦截、8GB 内存 / 2GB swap 急停）、`scripts/test_run_bounded.py`、`AGENTS.md`、`skills/{swarm-orchestrator,zray-constraints}/SKILL.md` 及 `docs/{todos_self_hosted.md,自举执行计划/HANDOFF.md}`（`ST-1..12` 队列），**提交 `W500` 时必须保留且不得还原**。

## 2. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确纠偏指令

1. **继续推进 `SJ-3`（`W500`），严禁还原已授权规则与队列改动**：
    - 保留 `W500` 在 `core`/`compiler`/`genz`/`lint`/`std`/`test/writable_buffers` 的有效改动，同时保留工作区中用户批准的防卡死与排队更新（`scripts/run_bounded.py`、`scripts/test_run_bounded.py`、`AGENTS.md`、`skills/swarm-orchestrator/SKILL.md`、`skills/zray-constraints/SKILL.md`、`docs/todos_self_hosted.md`、`docs/自举执行计划/HANDOFF.md`），随 `W500` 一并验证（`npm run test:rules`）并纳入提交。
2. **立即清理 885 个误格式化测试文件与临时残留**：
    - 保留 `packages/test/build.zig`、`packages/test/build/writable_buffers.zig`、`packages/test/tests/expressions/writable_buffers_test.zig` 与 `packages/test/tests/expressions/sj3_stage1_pilot/`；
    - 立即还原被 `dde4772d` 误格式化的 `packages/cli/tests/`（27 文件）与 `packages/test/tests/` 中其余 858 个无关测试文件，并删除仓库根目录的 `.gemini/` 与 `.codex_prompt_w500.txt`；随后复核 `git diff --check` 与 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve` 恢复 `AUDIT=PASS`。
3. **立即改回标准 `codex-worker` 派发方式**：
    - 后续再派任何 `codex-worker` 前，主控必须先用 `write_file` 将简报写入 `/tmp/<brief>.md`，只向 `flash_lite` 包装子代理传单行 `export ZXC_RESIDENT_GENERATOR=0 && skills/codex-executor/scripts/run_codex.sh ... -p /tmp/<brief>.md` 命令，并在子代理系统提示词中重申：严禁运行无路径 `zxc format --write`、严禁运行 `zig build`/`zig test`、严禁轮询或在仓库内创建 `.gemini/`。
4. **`W500 M2` 晋升 `stage0` 时补齐冷态 `zray -> bin` 实测并盯紧 `12.00s` 红线**：
    - 在 `W500 M2` 按 `plan-500.md` 完成 Stage 1 扫描试点（`>= 11.0 GB/s`）与 Tier 2 三阶段不动点晋升新 `stage0` 时，同步补测 `calc.zx` 与 `zxc-bootstrap` 全冷端到端 `zray -> bin` 耗时与峰值 RSS，并确认 `smoke` 耗时稳妥低于 `12.00s`；若仍贴近红线，在下波单独定位耗时增量。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
