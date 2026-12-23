# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-593.md](waves/wave-593.md)：完成 `DX-40`（`static_list` 扩展至全常量只读 `u8[][]` 与标量 `T?[]` 零分配静态提升，17,813 份编译产物常量 `.dupe(&[_]...)` 由 632 降至 **0**；纯 RX/ZX `scc_layers.zx` + `visit_body.zx` + `run_layer.zx` `.parallelMap` 单路径收敛并淘汰 30 个旧串行/冗余文件，`PROD_ZIG=+0/-0`；3× 空闲 `smoke_stage1` 降至 **`11.23–11.26s / 458–463MB / 14.38MB`**），`packages/{compiler,cli}`、`test-ownership-contracts`（含 `dx40-static-list-tests`）、`test-function-updates`、`test-m2b`、`test:rules` (56/56) 与 `--diagnosis-gate` 全绿。

## Next Queue

1. **编译器优化与性能底座（`BT-11..25`）**：
    - `BT-11`（双层增量指纹 `interface_digest`/`body_digest` 与预编译只读 `std.zxcir`，`smoke_stage1` 增量路径）；
    - `BT-12..25`（经 `run_bench.py` / `run_subsystems.py --group BT-XX --assert-target` 逐项验证的硬件/代码生成优化）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
