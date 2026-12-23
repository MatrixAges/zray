# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-588.md](waves/wave-588.md)：完成 `BT-9`（5 级 `TestTier` 纯度自动分级、无 Span 规范 IR + `<Provider>` 指纹 BLAKE3 裁决缓存、`zxc test` 全套纯 ZX/RX 执行引擎与 1-Hop / `--all-reaching` 增量选测路由，`std:sys/process` 跨 ABI `columns.view` 适配）；`packages/compiler`、`smoke_stage1.py` (`11.63s / 424MB / 14.60MB`)、`packages/cli`、`test-standard-bt9-test-tier` (3/3)、`test-standard-bt8-security` (4/4)、`test-standard-test-doubles` (9/9)、`test:rules` (53/53)、`format:check`、`AUDIT=PASS PLAN=OK`、`REPO_RULES=PASS`。

## Next Queue

1. **薄宿主去重、编译器诊断增强与硬件布局性能里程碑（`DX-37` + `DX-38(2)` → `BT-10..25`）**：
    - `DX-37`（`audit_wave.py` 新增规则自查提示与统一 `ZXC_RT_*` 调试运行时去重）、`DX-38(2)`（`find_subsequent_ref.zx` 结构体展开死字段盲区修复 + `classify_expr.zx` 同类型 `.map()` 告警；`DX-38(3)` `enter.zx:55-75` 暂不动）；
    - `BT-10..25`（每项硬件与性能改造均经 `skills/blood-as-teacher/scripts/run_bench.py` 与 `run_subsystems.py --group BT-XX --assert-target` 过线）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
