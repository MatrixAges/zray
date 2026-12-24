# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-599.md](waves/wave-599.md)：完成 `MVS-0`/`TK-0` 原型 `GO` 验证（5 项全 `<= 1.01x` 耗时、`<= 1.03x` RSS、体积 `423.9 KB` vs `713.5 KB`）、`AR-32`（4 套 `43f` 重复遍历器统一收敛回纯 IR `uniqueness/owned/`、`fail-closed`、零 `AstLog` 污点）、`AR-22` 阶段 1（提取 `runtime_ast/` 物理删除 6 个运行时 `41f` 重复 `ast/*.zx`）与 `DX-43` `BT-16` 分组清理；`test-bt17` 5/5 + `test-ownership-contracts` + 9 核心套件全绿、3× `smoke_stage1` `11.97/11.94/11.92s`（`560/537/588MB`, `15.42MB`, `PASS`）、`str_push` `1.00x / 2.09MiB`、`alloc_churn_mixed` `0.73x / 2.98MiB`。

## Next Queue

1. **推进唯一新增语法特性 `inout`（`MVS-1..7`；[方案](../zx_inout_mutable_value_semantics_plan.md)）**：
    - `MVS-1`（词法/解析 `inout` 形参、调用点 `inout` 实参及局部槽位投影 + `core` IR 表扩展 + RX 禁调用 `inout` 函数 `E5` + `zxc format` 排版）；
    - `MVS-2`（函数内线性独占律与 NLL 活跃路径前缀树校验 `E1..E4`，全绿正反例单测）；
    - `MVS-3`（`genz` `*T` 单寄存器直降 + `Map.getOrPutDefaultPtr` 单次探测）→ `MVS-4`（三阶段自编译晋升 `stage0`）→ `MVS-5..7`（24B 单一所有者统一 ABI、消双套 `val_*`/`viw_*`、`AstState` `inout` 瘦身 `AR-22`/`DX-43` 收尾与 `BT-17`/`13..25` 全面过线）。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `BT-12` / `BT-16` / `DX-42` → `BIR-0..4` / `GBIR-0..5` → `AR-6` / `AR-1..3` / `AR-8` / `AR-24` / `AR-28`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
