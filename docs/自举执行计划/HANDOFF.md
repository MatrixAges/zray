# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w659-stage3/bin/zxc-bootstrap`（`14,983,136 B` / `14.29 MiB`, `SHA-256 ece25a8c3a29086e4bf11527d91b583bf195be10473562ae86a5c26c70cf8a8f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-664.md](waves/wave-664.md)：收口 `[x] TK-0..4`，落地 `BT-12` 归约/逐元素 SIMD 向量化、过程间/守卫边界证明 + 模块级 CSR `CallerIndex`、顶层无存储分配回卷（`@/ast/emit` `mut ctx`）与 `generate_parser`/`resident` 阶段错误上下文；`w664-stage1` `15.91 MiB`（3x 冒烟 `10.35–10.39s / 268–277MB`），隔离 `BT-12` BVR `8/9` `<= 1.06x`（`0` 失败/`0` 校验偏差）。

## Next Queue

1. **紧邻待办规划（`plan-665`）**：
    - `[ ] DX-83`（`bootstrap_tool.zig` `seed.tar.gz` 回退 stderr 告警 + `generate_parser.zig`/`resident/service.zig` 阶段错误上下文）。
    - 收口 `[ ] BT-12` 余项（`nbody` `1.29x`、`analysis/entry/` 单点 `inline fn`）与 `[ ] BT-22`（纯叶子自动内联 + 循环不变 SIMD LUT 提升，打通 `utf8_validate_16mb` / `hex_decode` / `compress_gzip` 解码）。
2. **后续基准与自举队列**：
    - 剩余 `BT-13..20`/`BT-25..29`，随后 `SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
