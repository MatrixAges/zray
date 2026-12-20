# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w539-stage3/bin/zxc-bootstrap` (`12.83 MB`, `13,455,232 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `50ef6813795d271854f95d1752fe695482269dc3f917d6d81ad571b5c72e0356`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-539.md](waves/wave-539.md)：完成 `FS-3a` 源码实现 Capability Effect Module（`export capability`/`export hook`/`#__zx_cap_` 标签/效应封口/`<Provider>` 重写，零 IR 格式改动），修复 `genz` `result_publish`/`fallthrough` 悬空 AST 文本 UAF（`test-state` 8 处 SEGV 清零）、`validate.zig` 栈缓冲对齐与 `allocation_testing.zig` `.@"64"` 块对齐确定性，并按用户要求放宽 13 MB 体积硬限为信息记录。晋升三阶段逐字节不动点 `w539-stage3`（`12.83 MB`, 4/4 隔离冒烟 `11.14–11.53s / 418–420 MB`, `emit 7034–7079ms`）；全量回归、`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`AUDIT=PASS`（`--diagnosis-gate`）全绿。

## Next Queue

1. **推进 `FS-3b`（`--wave-gate`，需累积 `>= 3,000` 生产 `.rx`/`.zx` 新增行与真实模块工作量证明）**：将 `packages/std/src/` 系统/I/O/密码学模块迁入纯 RX/ZX（先迁 4 个非 bootstrap 模块 `std:{log,random,time,http}`，再迁 `std:{process,os,child_process,fs,crypto/blake3}`，补齐 `std:sys/{io,process,http}` 薄原语）。
2. **随后推进 `FS-4` / `SH-Phase 0`–`SH-Phase 6` / `FS-5` / `CB-1/2` / `GW-2..6` / `CB-3`**。
