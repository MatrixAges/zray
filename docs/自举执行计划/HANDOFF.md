# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-596.md](waves/wave-596.md)：完成并勾选 `[x] AR-16`（同步落地 `BT-12` 确定性边界证明与零检索回放核 `bounds/witness*.zx`、`FactIndex` 符号索引、`ListUpdate` 错误集对齐、`ZXC_BACKEND_DIFF=1` 与 `test-bounds-proof` `13/13`，BVR 6/9 项 `IndexOutOfBounds` 清零且 `vec_sum_i64` `0.93x`/`hashmap` `1.01x`/`gzip_enc_text` `0.70x`，合入 `[ ] DX-42` 并移除单文件 `.zig` 50 行上限；3× 隔离 `smoke_stage1` `11.35–11.50s / 518–529MB / 14.81MB`；保留 `[ ] BT-12` 待下游 `BT-16`/`BT-17`/`BT-22`/`BT-24`/`BT-25`）。

## Next Queue

1. **编译器优化与性能底座（`BT-12..25` + `DX-42`）**：
    - `BT-16`（循环/小对象零堆 scratch 与分级小块 Slab 分配器，攻克 `heapsort`/`hashmap`/`gzip` RSS 与 `bitset_and`/`wire_varint_codec` 分配开销）与 `BT-17`（全量 BVR+forest+子系统基准驱动的通用消融）；
    - `BT-22`/`BT-24`/`BT-25`（纯叶子 SIMD/常量提升与流式零物化编解码，收口 `[ ] BT-12`）及 `DX-42`（`SKILL.md` `FixedArray` 文档与 `bounds/` 去重收敛）；
    - `BIR-0..4` 与 `GBIR-0..5`。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-6`（已解锁：`AR-16` 完成）→ `AR-1..3` → `AR-8`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
