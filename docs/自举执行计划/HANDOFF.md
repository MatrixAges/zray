# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w651-stage3/bin/zxc-bootstrap`（`14,884,560 B` / `14.19 MiB`, `SHA-256 33ad68758d1bf4c0ba116f92a7b9eb04b32e3b848835ea106debf078816584df`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-651.md](waves/wave-651.md)：闭环 `[x] DX-77`（`std:encoding`/`std:encoding/codec` 与 UTF-8/float 单一事实源收敛）、新增 `genz` 连续切片回绕求和 SIMD 向量化降级，并落地 pure-ALU Hex 解码、`parseDecimalU64` SWAR 热路径、AArch64 8 路 BLAKE3、`16-way` PMULL CRC-32、12 位融合 `inflate`、`deflate` `head_long` 与 `csv`/`json/stream` 优化（`AR-31`，零 `skills/blood-as-teacher/` 改动）；单区 `w651-stage2 == w651-stage3`（`14,884,560 B`），3x `smoke_stage1.py` `10.09–10.30s / 252MB`。

## Next Queue

1. **孤立基准复测与 `BT-22`/`BT-23`/`BT-25` 闭环**：
    - 跑 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --assert-target` 验证 `BT-22`/`BT-23`/`BT-25` 及 `f64_parse_and_fmt`/`hex_encode`，全过即关闭勾选；若有残留单项则直接针对生成 Zig 收口。
2. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-26..29`、`TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
