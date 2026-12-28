# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w668-stage3/bin/zxc-bootstrap`（`15,196,560 B` / `14.49 MiB`, `-Dgenerated-partitions=0`, `SHA-256 4e6a36a5abdb53f43a3d4b858dfee0db31d8350b82ae5943bf3d86075ff5cd9f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-669.md](waves/wave-669.md)：完成 `[x] PW-4`（同步 `SKILL.md`、`rules/`、`docs/` 与官网 `en/zh/ja/ko` 四语种文档，补全 `doc_examples_drift_test.ts` 正反例编译器校验 `4/4 PASS` / `checked=94`，正式收口 `PW-1..4`）。

## Next Queue

1. **紧邻巡检专项规划（`plan-670`：`[ ] DX-85`）**：
    - 把 `cap_rewrite.zig` `+500L` 手写 Zig 逻辑迁回纯 RX/ZX，统一 `core/{expression_table,control_table,store_table/const.zx}` 单一事实源，并按编译档位分组 `scripts/smoke_stage1.py` 历史 RSS 对比曲线。
2. **后续基准与自举队列**：
    - 收口 `[ ] BT-12` 余项与 `[ ] BT-22`、`[ ] DX-84` 余项，随后 `BT-13..20`/`BT-25..29`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
