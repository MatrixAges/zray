# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-589.md](waves/wave-589.md)：完成 `DX-37`（`genz/rt_debug_flags` 共享 AST 辅助、合并 `core/memory/` 4 份碎裂 Zig 至 `debug_rt.zig`、`audit_wave.py` 同目录内聚豁免与 `--cohesive-host`）及 `DX-38(2)` 阶段清理（`reachable` 展开过滤、同型 `.map()` 严格所有权放行与 14 处冗余 `copy(...)` 消除）；`packages/{compiler,cli}`、`smoke_stage1` (`11.60s / 425MB`)、`test-ownership-contracts` (161/161)、`test-function-updates`、`test-arena`、`test-rt-debug`、`test-m4`、`test-verify` (8/8)、`test-standard-test-doubles` (9/9)、`test-standard-bt8-security` (4/4)、`test:rules` (55/55)、`format:check`、`AUDIT=PASS PLAN=OK`。

## Next Queue

1. **所有权/硬件布局与性能里程碑（`DX-38(2)` 余项 + `BT-10..25`）**：
    - `BT-10`（字段级读写效应摘要、`zoekt_search` 线性独占透传与早退释放借用；联动收口 `DX-38(2)` 路径敏感读摘要与 `BorrowedInput` 自动 COW；`run_subsystems.py --group BT-10 --assert-target`）；`DX-38(3)` `enter.zx:55-75` 仍待用户确认；
    - `BT-11..25`（每项硬件与性能改造均经 `skills/blood-as-teacher/scripts/run_bench.py` 与 `run_subsystems.py --group BT-XX --assert-target` 过线）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
