# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-699.md](waves/wave-699.md)：完成 `KIT-4`（新增 94 个纯 `.zx` 文件覆盖域 IV 6 类与域 V 4 类共 10 类结构，`packages/kit` 累计 31 类 / 357 `.zx`；同步补齐 `test-kit-text` / `test-kit-spatial` 与 10 项四方基准，并修正 `vp_tree` `Metric.Cosine` 弦距三角不等式），全部 **5/5** 单测套件（10/10）全绿（32s），**31/31** 项四方基准 `0` 校验和偏差（`symspell_lookup` `1.03x`/`0.56x`，`interval_tree_stab` RSS `11.09MiB`、`inverted_index_gallop` RSS `7.06MiB` 等已锁定为 `KIT-6` 探针；`.blood/` 已加入 `.gitignore`）。

## Next Queue

1. **`KIT-5`（[zx_kit_data_structures_plan.md](../../zx_kit_data_structures_plan.md)，不含官网）**：`KIT-1..4` 已完成（31 类）；下一步规划 `plan-700.md` 启动 `KIT-5`（域 VI 6 大模块簇：`graph` + CSR/图论算法、`persistent_map`/`persistent_set` HAMT、`persistent_vec`/`persistent_stack`、`history` 时间旅行 + `packages/kit/src/index.zx` 汇总全包 37 exports）。
2. **`KIT-5..7` / `GS-1..4` / `DX-97..101, DX-105..109` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
