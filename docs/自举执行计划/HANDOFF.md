# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w659-stage3/bin/zxc-bootstrap`（`14,983,136 B` / `14.29 MiB`, `SHA-256 ece25a8c3a29086e4bf11527d91b583bf195be10473562ae86a5c26c70cf8a8f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-659.md](waves/wave-659.md)：完成 `[x] MP-4`（清零全仓 366 处原始 `>=3` 层 `../../../`、修复 RX `<Call fn="pkg/..." />` 跨包解析并核验生成 `.zig` 逐字节一致；开启 `zxc format` ZX/RX 实时 `..N/` 折叠、`zxc lint` 升格阻断 `error[deep-relative-import]` 并透出；Clean-cache `w659-stage1 == w659-stage2 == w659-stage3` **`14,983,136 B`**，3x 冒烟 `10.06–10.17s / 253MB`，全部下游测试通过）。

## Next Queue

1. **模块路径与前缀专项（紧邻下一波）**：
    - `MP-5`（四大包 `pkg.yaml` `prefixes` 落地、深层 `@/` 与 `^<dir>/` 瘦身及高密度文件局部 `prefix` 抽取，核验生成 `.zig` 逐字节一致、`zxc lint` 与 `smoke_stage1.py`）→ `MP-6`（同步 `SKILL.md`/`rules/`/`docs/`/官网四语种文档与 `doc_examples_drift_test.ts`）。
2. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-22`/`BT-25`、`BT-26..29`、`TK-2..4`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
