# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w671-stage3/bin/zxc-bootstrap`（`15,229,376 B` / `14.52 MiB`, `-Dgenerated-partitions=0`, `SHA-256 bcde6544e8f9da07701ca8ffa3733e8a3714f54cc3fef4bb3d5c15e09049f570`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-672.md](waves/wave-672.md)：完成 `[x] DX-88`（`-Dzxc` 预编工具复用 + `packages/test` 默认 `.safe`，5 套测试连续 `< 4 GiB` RSS 且缓存 `47 GB -> 1.9 GB`）与 `[x] BT-22` / `[x] BT-12`（`level_two_table_wide.zx` `268L` 31 位带标签 1 路短+长链式匹配：`BT-22` BVR `3/3`、`BT-12` BVR `9/9` 与 `compress_gzip` `4/4` 全面过线——`utf8_validate_16mb 0.65x`、`nbody 0.92x`、`gzip_enc_text 0.77x`、`gzip_dec_text 0.92x`、`gzip_enc_bin 0.79x`、`gzip_dec_bin 0.71x`；维持 `w671-stage3` 不变）。

## Next Queue

1. **`plan-673`**：推进 `[ ] DX-86` 第一步（同步非逃逸 `loop` 内允许对已声明 `mut` 形参/独占局部原地读写与透传，清除 `fused_fill.zx`/`fused_back.zx` 样板并用 `mut` 消除 `build_code.zx`/`emit_block.zx` 运行时 `cap!=0` 分叉）+ `[ ] DX-87`（清理 `rx/analysis/context/` 18 处 `copy(...).push(...)`）。
2. **后续队列**：`[ ] DX-84` 余项、`BT-13..20`/`BT-25..29`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
