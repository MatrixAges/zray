# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w535-stage3/bin/zxc-bootstrap` (`12.75 MB`, `13,372,496 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `3ae29751eed166c08ed7e1386b0760e6b91f9c638b6f143de385db53150e1f3d`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-535.md](waves/wave-535.md)：完整落地 `FS-2b`（`Atomic<T>`、`MemoryOrder`、`AlignedSlice<T, Align>`、`PageRegion`、`spinLoopHint`）并晋升三阶段不动点 `w535-stage3`（`12.75 MB`，距 `13.00 MB` 余 `0.25 MB`；稳态冒烟 `11.31–11.35s / 417–419 MB`，首跑冷抖动 `12.40s`；隔离全冷 `copy_bytes.rx --no-cache` 基线 `13.84s / 419.4 MB / 518 KB`）；`test-fs2b` 10/10 与全量回归、`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`AUDIT=PASS`（`--diagnosis-gate`）全绿。

## Next Queue

1. **推进 `FS-2c`（[zx_fs2_system_cabi_plan.md](../../zx_fs2_system_cabi_plan.md)）**：实现 `export extern "c"` C-ABI 导出声明、布局与类型校验、结合 `S3` `ref` 的句柄契约及正反例测试与三阶段 `stage0` 晋升（解锁 `FS-4` 轨 2 `packages/napi`）。
2. **随后推进 `FS-2d`**：特权类型化 Zig `std.*` 绑定（`std.{Io,posix,http,crypto,compress,process}`）+ 三阶段晋升，解锁 `FS-3` 与 `FS-5`；留意 `zxc-bootstrap` 体积余量 `0.25 MB` 与稳态冒烟 `11.31s`（接近 `12.0s`）。
