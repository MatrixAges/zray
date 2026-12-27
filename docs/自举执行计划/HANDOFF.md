# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w653-stage3/bin/zxc-bootstrap`（`14,950,224 B` / `14.26 MiB`, `SHA-256 26e29add7143027b5e95b02e9ff568382501d7de219cdf842b4a03ad75c690fd`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-653.md](waves/wave-653.md)：完成 `[x] DX-78`（`genz/bounds` 5 项通用证明升级、`invariant_check` 合并入 `invariant.zx`、`RecordAccessFact` / 控制流检查点隔离与 `Vec<T, N>` cast 降级）、`std:compress/inflate` 掩码清理、`.fast` `.strip` 对齐，并闭环 `[x] BT-23` 与 `DX-68(1)` 核对、`DX-79` 补充及 `[ ] DX-80` 登记；单区 `w653-stage2 == w653-stage3`（`14,950,224 B`），3x `smoke_stage1.py` `10.06–10.18s / 252–254MB`。

## Next Queue

1. **`Plan 654`（`DX-79` + `DX-80`）**：
    - 统一 `genz/bounds` 中 `upper_*` / `witness_*` 核心步进规则、用原生 `mut` 清理 3 处单轮假 `loop`、收紧只读 `Alias[]` `ownership-conflict` 误报与类型混放，并补齐 `SKILL.md` / `rules/代码规范.md` `mut` 文档与 `packages/test/build.zig` `.strip`/分片评估。
2. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-22`/`BT-25`、`BT-26..29`、`TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
