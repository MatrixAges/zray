# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w647-stage3/bin/zxc-bootstrap`（`14,835,296 B` / `14.15 MiB`, `SHA-256 79f1d628ad44ca73527813f6a6aa086050c464d6ca7023a41f0b4a9fbd74b79c`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-647.md](waves/wave-647.md)：编译器/标准库能力扩展与 `[x] DX-74` 收口（`AR-31` 零基准改动）：放开纯 SIMD/叶子 `inline fn`（含 `SetEvalBranchQuota(100_000)` 编译配额修复）、修复 `try`-capture 分配传播入 caller `zx_iteration_arena`、抽取共享 `expression_allocates.zx` 收口 `DX-74`，新增 `integer.parseDecimalU64`、硬件 SHA-256 / 多路 SIMD BLAKE3、流式零分配 `std:csv`/`std:json`/`std:compress`；单区 `w647-stage2 == w647-stage3`（`14.15 MiB`），3x 空载冒烟 `9.97–10.09s / 251–253MB`（较 `w645` 再降 `2MB`），已立项 `[ ] DX-75`。

## Next Queue

1. **纯基准对接与闭环验收（`Plan 648`, `AR-31`）**：
    - 更新 `skills/blood-as-teacher/` 中 `str_to_u64`/`csv_bench`/`json_ndjson_bench` 接入 `w647` 新流式 API，在完全空闲环境下以 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --assert-target` 实测 `BT-22`、`BT-23`、`BT-25` 及 `MVS-6` 剩余 BVR 基准（发现剩余编译器/标准库瓶颈即建新编译器优化计划修实后再跑），随后修复 `DX-73`/`DX-75` 并推进 `MVS-7`、`BT-12..20`、`BT-26..29`。
2. **编译器与自举后续队列**：
    - 推进 `TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
