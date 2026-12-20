# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w538-stage3/bin/zxc-bootstrap` (`12.80 MB`, `13,422,016 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `df626c5e9f60a13c16e7fcba3369088808907317dab8a73b992e5e9010e03d89`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-538.md](waves/wave-538.md)：A/B 实测否决 1024B 跨分区上限并保留 `std:cli`；落地 `genz` 热路径优化（`has_atomic.zx` O(1)+SIMD、`eligible_non_atomic.zx` 去重、零分配 `qualify.zx`），晋升逐字节不动点 `w538-stage3`（`12.80 MB`, 4/4 隔离冒烟 `11.13–11.56s / 418–420 MB`, `emit 6997–7058ms` 较 `w537` `-250ms`；隔离全冷 `copy_bytes.rx --no-cache` `15.58s / 421.5 MB / 518.0 KB`；只读 `-Dgenerated-partitions=2` 探针 `12.30 MB / -0.50 MB`, 稳态 `11.13s / 418 MB`）；全量回归、`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`AUDIT=PASS`（`--diagnosis-gate`）全绿。

## Next Queue

1. **推进 `FS-3a`（可选先切 `CAP=2` 释放 `0.50 MB` 体积余量）**：落地源码实现 Capability Effect Module 机制（`export capability`/`export hook`/`#__zx_cap_` 标签/效应封口/`find_method`/`<Provider>` 重写），先迁 4 个非 bootstrap 模块（`std:{log,random,time,http}`），随后 `FS-3b` 迁 `std:{process,os,child_process,fs,crypto/blake3}`（注意 `--wave-gate` 需累积 `>= 3,000` 生产 `.rx`/`.zx` 新增行与真实模块工作量证明）。
2. **随后推进 `FS-4` / `SH-Phase 0`–`SH-Phase 6` / `FS-5` / `CB-1/2` / `GW-2..6` / `CB-3`**。
