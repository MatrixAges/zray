# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w534-stage3/bin/zxc-bootstrap` (`12.63 MB`, `13,239,440 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8778ce97fa7a2d181d6d2ae739721ed43de66396062ecc7ddc9063355848c8db`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-534.md](waves/wave-534.md)：晋升三阶段不动点 `w534-stage3`（`12.63 MB`，距 `13.00 MB` 余 `0.37 MB`；稳态冒烟 `10.88–10.90s / 408–410MB`，首跑冷抖动 `12.07s`），修复 4 项根因（`Kind.Vector` `return_only`、`scan.zx` `ast_rows`/`lowering_host` 保活、`abi_state` 入参借用守卫、`qualify.zx` 迭代化与 Debug `-fstrip`），物理删除 12 个旧 `FS-1` `.d.zx`/`.zig` 文件并清零 `zxc_string`/`generated_string`，全面勾选完成 `FS-1`；全量测试、`unref=0`、`REPO_RULES=PASS` 与 `format.mjs --check` 全绿。

## Next Queue

1. **补测隔离全冷 `zray -> bin`（`calc.zx` / `copy_bytes.rx --no-cache`）并检查 `zxc-bootstrap` 体积与冷启动耗时余量**：确认 `12.63 MB`（余 `0.37 MB`）与冷跑 `12.07s` 收敛方向。
2. **推进 `FS-2b`（[zx_fs2_system_cabi_plan.md](../../zx_fs2_system_cabi_plan.md)）**：实现 `Atomic<T>`、`MemoryOrder`、`AlignedSlice<T, A>`/`PageRegion`、`spinLoopHint` 全链路语言能力与正反例测试，随后衔接 `FS-2c`/`FS-2d` 与 `FS-3`–`FS-5`。
