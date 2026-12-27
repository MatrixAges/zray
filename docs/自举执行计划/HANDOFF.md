# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w647-stage3/bin/zxc-bootstrap`（`14,835,296 B` / `14.15 MiB`, `SHA-256 79f1d628ad44ca73527813f6a6aa086050c464d6ca7023a41f0b4a9fbd74b79c`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-648.md](waves/wave-648.md)：纯基准对接与孤立验证（`AR-31`，零 `packages/` 改动）：`csv_parse_18k`（`0.701ms / 2.88MiB`, `0.80x` Blood）、`utf8_validate_16mb`（`0.96x`）、`sha256_16mb`（`0.69x`）、`csv_count_18k`（`0.55x`）、`regex_teddy_16`（`0.61x`）、`gzip_enc_text`（`0.74x`）及 `MVS-6` 6 项 BVR（`0.40x–1.00x`）全过线；`json_ndjson_64k`（`1.24x`）、`str_to_u64`（`1.88x`）、`hex_decode`（`2.47x`）、`blake3_16mb`（`1.76x`）、`gzip_dec_text`（`3.18x`）、`gzip_enc_bin`（`1.83x`）与 `gzip_dec_bin`（`1.35x`）待 `Plan 649` 根治（`BT-22`/`BT-23`/`BT-25` 暂不勾选）。

## Next Queue

1. **编译器 / 标准库 / 工具根因修复（`Plan 649`, `AR-31`）**：
    - 诊断并修复 `str_to_u64`、`hex_decode`、`blake3_16mb`、`json_ndjson_64k` 与 `gzip_{dec_text,dec_bin,enc_bin}` 剩余编译器/标准库瓶颈，并顺手收口 `DX-73`（`smoke_stage1.py` 曲线正则）、`DX-75` 与 `MVS-6` 编译器 `AstState` 组合子。
2. **后续基准与自举队列**：
    - `MVS-7`、`BT-12..20`、`BT-26..29`、`TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
