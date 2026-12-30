# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-698.md](waves/wave-698.md)：完成 `KIT-3`（新增 113 个纯 `.zx` 文件覆盖域 II 6 类有序/区间/矩阵结构，`packages/kit` 累计 21 类 / 263 `.zx`；同步补齐 `test-kit-ordered` 与 6 项四方基准），`test-kit-pilot` / `test-kit-containers` / `test-kit-ordered` 全绿，全部 **21/21** 项四方基准 `0` 校验和偏差（`fenwick_prefix` `0.65x`/`1.03x`、`ordered_map_btree` `1.06x`/`1.12x`、`matrix_ikj_mul` `2.92x`/`1.43x` 与 `skip_list_ordered` RSS `7.08MiB` 已锁定为 `KIT-6` 探针）。

## Next Queue

1. **`KIT-4`（[zx_kit_data_structures_plan.md](../../zx_kit_data_structures_plan.md)，不含官网）**：`KIT-1..3` 已完成（21 类）；下一步规划 `plan-699.md` 启动 `KIT-4`（域 IV 6 类：`Trie`/`TrieMap`/`SuffixArray`/`InvertedIndex`/`SymSpell`/`FuzzyMap` + 域 V 4 类：`IntervalTree`/`KdTree`/`BkTree`/`VpTree` + 单测与四方基准）。
2. **`KIT-4..7` / `GS-1..4` / `DX-97..101, DX-105..108` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
