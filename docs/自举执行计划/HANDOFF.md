# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-697.md](waves/wave-697.md)：完成 `KIT-2`（新增 99 个纯 `.zx` 文件覆盖域 I 6 类与域 III 5 类共 11 类结构，`packages/kit` 累计 15 类 / 150 `.zx`；同步补齐 `test-kit-containers` 与 11 项四方基准），`test-kit-pilot` + `test-kit-containers` 全绿（1m32s），全部 **15/15** 项四方基准 `0` 校验和偏差（`bi_map_churn` `0.87x`/`0.47x`、`multi_set_ops` `0.82x`/`0.59x`、`multi_map_chains` `0.99x`/`0.86x`、`bloom_filter_blocked` `0.95x`/`1.02x`、`disjoint_set_uf` `0.99x`/`1.03x`、`bit_vector_rank_select` `1.02x`/`1.05x`）。

## Next Queue

1. **`KIT-3`（[zx_kit_data_structures_plan.md](../../zx_kit_data_structures_plan.md)，不含官网）**：`KIT-1..2` 已完成（15 类）；下一步规划 `plan-698.md` 启动 `KIT-3`（域 II 6 类：`OrderedMap<K, V>`/`OrderedSet<K>`/`SkipList<K, V>`/`FenwickTree`/`SegmentTree`/`Matrix` + 单测与四方基准）。
2. **`KIT-1..7` / `GS-1..4` / `DX-97..101` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
