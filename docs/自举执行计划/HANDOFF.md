# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-591.md](waves/wave-591.md)：完成 `DX-38`（`find_subsequent_ref.zx` `Object.evaluation` 展开基屏蔽与整结构体逃逸检查恢复、`enter.zx:55-75` 保留现状并加强纯辅助建议、`std:test/fs` 纯只读 `require_dir.zx` 与 `test_doubles/fs` + `verify` 全清 20 处冗余 `copy(...)`）；`smoke_stage1` `11.72s / 426MB`、`packages/{compiler,cli}`、`test-ownership-contracts` (166/166)、`test-dx123` (25/25)、`test-m4`、`test-standard-test-doubles` (9/9)、`test-standard-bt8-security` (4/4)、`test-verify` (8/8)、`test-library-rx-boundary` (8/8)、`test-function-updates`、`test:rules` (56/56) 全绿。

## Next Queue

1. **体验收口与性能/编译器底座优化（`DX-39` + `BT-11..25`）**：
    - `DX-39`（`standard-bitset` 300 组 fuzz 单独编为 `ReleaseSafe`，收回 `BT-10` 引入的 `smoke_stage1` 耗时增量至 `<= 11.4s` 并补 `find_subsequent_ref.zx` `lhs < count` 防御）；
    - `BT-11..25`（双层增量指纹/`std.zxcir` 与各项经 `run_bench.py` / `run_subsystems.py --group BT-XX --assert-target` 过线的硬件/性能改造）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
