# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w649-stage3/bin/zxc-bootstrap`（`14,835,296 B` / `14.15 MiB`, `SHA-256 aa49e31f1fa08e8dd7390ae3d45ba24546c02f131e4c9165cf0ad24141561eb9`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-649.md](waves/wave-649.md)：编译器/标准库/工具根因修复（`AR-31`，零 `skills/blood-as-teacher/` 改动）：闭环 `[x] DX-73` 与 `[x] DX-75`（`mut-lowering-tests` `23/23`），并完成 `SimdBlake3` 4x4 向量转置/零溢出调度、`parseDecimalU64` 去越界与 `loadU{32,64}Le`、`hex_decode` 64B 查表解码、`json/stream` 与 `compress/{inflate,deflate}` 零拷贝流式热路径优化；单区 `w649-stage2 == w649-stage3`（`14,835,296 B`），3x `smoke_stage1.py` `10.10–10.35s / 251–253MB`（历史曲线完整恢复）。

## Next Queue

1. **孤立基准复测与收口（`Plan 650`, `AR-31`）**：
    - 跑 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --assert-target` 验证 `BT-22`/`BT-23`/`BT-25`（达标项即时勾选 `[x]`）；若仍有少量编译器共性缺口，则按 `[ ] DX-76` 等推进下轮编译器波。
2. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-26..29`、`TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
