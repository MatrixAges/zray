# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w659-stage3/bin/zxc-bootstrap`（`14,983,136 B` / `14.29 MiB`, `SHA-256 ece25a8c3a29086e4bf11527d91b583bf195be10473562ae86a5c26c70cf8a8f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-662.md](waves/wave-662.md)：收口 `[x] MVS-6`（实测 `nested_map_vec_mut` `0.40x`、`alloc_churn_mixed` `0.76x`、`map_insert_u64` `0.79x`、`str_push` `1.00x`、`forest_lru_64x64` `0.67x`、`interner_100k` `0.81x`、`map_count_words` `0.96x`、`brc_10m` `1t 1.04x / par 0.81x`）与 `[x] MVS-7`（抽共享 SIMD `@frontend/line_map` barrel 替代 `e3.zx`/`metadata.zx` 重复行号计算，落地 `copy-map-get-then-set` 与 `prefer-mut-struct-roundtrip` 规则及 39/39 单测，同步全仓与官网四语种所有权文档及 `doc_examples_drift_test.ts` 3/3；`w662-stage1` `14.29 MiB`，3x 冒烟 `10.15–10.16s / 254MB`），`MVS-0..7` 全线收官。

## Next Queue

1. **紧邻待办规划与基准主线（`plan-663`）**：
    - 梳理 `TK-2..4` 已被 `MVS` / `AR-22` / `AR-32` 收敛的收口状态，随后推进 `BT-12`（纯 ZX 零 SMT 确定性边界证明核）及剩余 `BT-13..20`/`BT-22`/`BT-25..29`。
2. **自举与后置架构队列**：
    - `SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
