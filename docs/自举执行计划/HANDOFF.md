# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w537-stage3/bin/zxc-bootstrap` (`12.80 MB`, `13,422,032 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `9cb719416ecd77b09046b16a830b70f3b4a6cbb97a6d2c5ced5006c9f2c9ed51`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-537.md](waves/wave-537.md)：完整落地 `FS-2d`（`std:sys/{io,http,crypto,compress,process}` 特权类型化绑定、编译期与 `zxc lint` 路径边界、`<Provider>` 能力白名单、`generate_types.zig` 排除合成导入），`FS-2` 全项完成并晋升三阶段逐字节不动点 `w537-stage3`（`12.80 MB`，`+0 B` vs `w536-stage3`，余 `0.20 MB`；隔离冒烟 4 连 `11.38–11.74s / 420–421 MB`）；`test-fs2d` (9/9)、`test-standard-resources` (HTTP 70/70, stdio 50/50)、`test-toolchain` (8/8)、`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`AUDIT=PASS`（`--diagnosis-gate`）全绿。

## Next Queue

1. **推进 `FS-3`**：使用 `FS-2d` `std:sys/*` 绑定将 `packages/std/src/` 剩余系统/IO/HTTP/密码学 `.zig`（`fs`, `process`, `process_stdio`, `child_process`, `os`, `time`, `log`, `http`, `crypto/{blake3,random,sha256}`）迁入 RX/ZX 并物理 `git rm`（注意 `--wave-gate` 需累积 `>= 3,000` 生产 `.rx`/`.zx` 新增行与真实模块工作量证明）；留意 `zxc-bootstrap` 体积余量仅 `0.20 MB` 与稳态冒烟 `11.38s`（接近 `12.0s`）。
2. **随后推进 `FS-4` / `SH-Phase 0`–`SH-Phase 6` / `FS-5` / `CB-1/2` / `GW-2..6` / `CB-3`**。
