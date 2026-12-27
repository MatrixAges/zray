# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w645-stage3/bin/zxc-bootstrap`（`14,884,608 B` / `14.20 MiB`, `SHA-256 622f0f998d7311c5e928d20351292e104f6910c1b5434d35bf9dbb3074371cc2`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；跑基准用 `--zxc ./zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-646.md](waves/wave-646.md)：纯基准隔离验证与收口（`AR-31`，零编译器改动）：`brc_10m_par` 跑出 `11.2ms` / `171.67 MiB`（`0.81x` Blood `13.8ms`，较先前的 `300.4ms / 5.23 GiB` 提速 **26.8x**、内存降 **30.5x**），`brc_10m_1t` `40.5ms / 136.77 MiB`（`1.03x`），`tasks_par_packed` `0.570ms / 9.19 MiB`（`0.56x`），以及 `BT-21` 全部 BVR（`nested_map_vec_mut` `0.60x`、`map_count_words` `0.92x`、`interner_100k` `0.84x`）均 `100%` SHA-256/校验一致通过 `--assert-target`，收口 `[x] BT-21` 与 `[x] BT-24`。

## Next Queue

1. **剩余性能基准与 `MVS-6` / `BT-25` / `BT-22..23`**:
    - 推进 `BT-25` 剩余流式标准库（`std:csv`、`std:json/ondemand`、`std:compress`）、`BT-22`/`BT-23` 与 `MVS-6` 剩余 BVR 基准 + `AstState` 组合子、随后 `MVS-7`、`BT-12..20`、`BT-26..29`。
2. **编译器与自举后续队列**:
    - 推进 `TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
