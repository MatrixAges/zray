# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w650-stage3/bin/zxc-bootstrap`（`14,851,712 B` / `14.16 MiB`, `SHA-256 09c47d01bb5eee64874b15033c9a4851cefdf5998cdc024bb3146703e8ac439d`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-650.md](waves/wave-650.md)：编译器/标准库根因优化（`AR-31`，零 `skills/blood-as-teacher/` 改动）：闭环 `[x] DX-76`（`bounds/alias_facts.zx` + `branch_bounds.zx` 跨分支上界交集、只读循环捕获切片去 `fromSlice`、`std:bytes` 小端读取复用 `simd.loadU{32,64}Le`），并修复 `crypto_blake3_core` / `simd_core` align-1 标量化加载、`encoding_std/decode_hex` 64B 查表解码、`parseDecimalU64` 重叠 SWAR 及 `compress`/`csv`/`json/stream` 热路径；单区 `w650-stage2 == w650-stage3`（`14,851,712 B`），3x `smoke_stage1.py` `10.10–10.30s / 252MB`。

## Next Queue

1. **孤立基准复测（`Step 4`）与 `BT-22`/`BT-23`/`BT-25` 闭环**：
    - 跑 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --assert-target` 验证 `BT-22`/`BT-23`/`BT-25`，若全过则关闭勾选；随后的清理收 `[ ] DX-77`（`encoding` / `encoding_std` 单一事实源收敛）。
2. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-26..29`、`TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
