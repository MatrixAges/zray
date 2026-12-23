# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-592.md](waves/wave-592.md)：完成 `DX-39`（`standard-bitset` Debug 300 组差分 fuzz 改以 `ReleaseSafe` 编译将 `test-standard-resources` 从 `17m32s` 降至 `6m10s`；全仓 `genz/analysis` + `printer` 纯 ZX `Array.filled`/预分配瘦身与 `find_subsequent_ref.zx` `lhs < count` 防护，3× `smoke_stage1` 回落至 `11.56–11.59s / 406–408MB / 14.38MB`，`PROD_ZIG=+0/-0`）；`packages/{compiler,cli}`、`test-standard-bitset`、`test-standard-resources`、`test-ownership-contracts`、`test-function-updates`、`test:rules` (56/56) 与 `--diagnosis-gate` 全绿。

## Next Queue

1. **编译器优化与性能底座（`DX-40` + `BT-11..25`）**：
    - `DX-40`（`genz` 非空静态常量只读数组字面量零分配提升 + 还原 `keyword.zx` 紧凑候选表 + 纯 RX/ZX 批调度实现并行 SCC 分层 `Basis` 与 `collectCallees` 边界/线性去重，将 `smoke_stage1` 进一步压至 `<= 11.4s`）；
    - `BT-11..25`（双层增量指纹/`std.zxcir` 与各项经 `run_bench.py` / `run_subsystems.py --group BT-XX --assert-target` 过线的硬件/性能改造）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
