# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-597.md](waves/wave-597.md)：完成并提交 `BT-16` 核心底座（16-way SIMD SwissTable `zx.Map` + ARM64 NEON `shrn` 组匹配 + O(1) swap-remove `delete` + 短串哈希/等值快路径、内联 `pushExclusive` 2x 扩容与自适应 MSD/IPS4o 整数基数排序 + 2-寄存器无分支 `finishWindow`）；`vec_push_pop` `0.49x`、`vec_push` `0.45x`、`bytes_push` `0.99x`、`map_u64_lookup` `0.73x`、`map_insert_u64` `0.86x`、`map_str_insert` `0.92x`、`zoekt_query` `0.50x`、`zoekt_build` `1.07x`；3× 隔离 `smoke_stage1` `11.77–11.78s / 506–561MB / 15.25MB`；保留 `[ ] BT-16` 与 `[ ] DX-43` 待 `BT-17` 等收敛。

## Next Queue

1. **编译器优化与性能底座（`BT-17` → 收口 `BT-12`/`BT-16`/`DX-43`）**：
    - `BT-17`（循环 scratch arena rewind 与线程本地分级小块 Slab / 空闲链表分配器，攻克 `map_insert_u64`/`nested_map_vec_mut`/`str_push`/`interner_100k`/`heapsort`/`hashmap`/`gzip` RSS 与分配延迟）；
    - `BT-19`..`BT-25`（SoA、`Map` 单次探测 `entry` 原语、`gzip`/1BRC mmap+SIMD，收口 `[ ] BT-12`/`[ ] BT-16`/`[ ] DX-43`）及 `DX-42`、`BIR-0..4`、`GBIR-0..5`。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-6` → `AR-1..3` → `AR-8`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
