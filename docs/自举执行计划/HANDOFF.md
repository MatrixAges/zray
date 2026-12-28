# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w668-stage3/bin/zxc-bootstrap`（`15,196,560 B` / `14.49 MiB`, `-Dgenerated-partitions=0`, `SHA-256 4e6a36a5abdb53f43a3d4b858dfee0db31d8350b82ae5943bf3d86075ff5cd9f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-668.md](waves/wave-668.md)：完成 `[x] PW-3`（干净缓存单分区 `ReleaseSmall` 三阶段自编译 `stage1==stage2==stage3` 逐字节不动点 `14.49 MiB` / `15,196,560 B`，3x `smoke_stage1 10.58–10.91s / 256MB`，`zxc_fast 31,272,432 B`、`packages/{compiler,pkgs,cli}` 与 9 项核心 `packages/test` 套件全绿，正式晋升 `w668-stage3` 为新 `stage0`）。

## Next Queue

1. **紧邻待办规划（`plan-669`：`[ ] PW-4`）**：
    - 全仓规范、技能与官网四语种文档同步及 `doc_examples_drift_test.ts` 防漂移闭环（更新根目录 `SKILL.md`、`rules/{代码规范,RX开发约定}.md`、`docs/{zx_design_doc,rx_design_doc,zx_state_hooks_plan,blood_as_teacher}.md` 与 `packages/website/content/docs/{en,zh,ja,ko}/`；前置 `[x] PW-3`）。
2. **巡检专项（`[ ] DX-85`，`PW-4` 后优先推进）**：
    - 把 `cap_rewrite.zig` `+500L` 手写 Zig 逻辑迁回纯 RX/ZX，统一 `core/{expression_table,control_table,store_table/const.zx}` 单一事实源，并按编译档位分组 `scripts/smoke_stage1.py` 历史 RSS 对比曲线。
3. **后续基准与自举队列**：
    - 收口 `[ ] BT-12` 余项与 `[ ] BT-22`、`[ ] DX-84` 余项，随后 `BT-13..20`/`BT-25..29`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
4. **`DX-63` / `DX-68(2)`** 保持待用户确认。
