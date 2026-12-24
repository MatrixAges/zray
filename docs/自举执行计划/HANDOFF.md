# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` `Gemini Hydrogen (High)` `Workspace="inherit"` 2–3 路严格互斥 `--owns` 并发推进，子代理禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-598.md](waves/wave-598.md)：完成并提交 `BT-17` 确定性内存模型核心底座（8 级 `zx.Arena` freelist/`LargeNode`、`zx_exec_arena` 入口回收、区域树 `live_region` 逃逸分层、O(T) 存储预计算、`Map.setSlow`/`setOwned`、`zx.drop` + `ListUpdate` 覆写释放与循环空切片复用 + fail-closed 预算收紧 + `modules.zig` 单批发射）；`alloc_churn_mixed` `0.73x / 2.98 MiB`、`map_insert_u64` `2.19 MiB (0.91x)`、`nested_map_vec_mut` `18.84 MiB`（-31.7×）、`zoekt_build` `168.95ms / 210.64 MiB (0.68x)`、`test-bt17` 5/5 + 8 核心套件全绿、3× `smoke_stage1` `11.72/11.91/11.73s` (`551/542/565MB`, `15.47MB`, `PASS`)；保留 `[ ] BT-17` 待 `TK-0..4` / `AR-32` / `BT-19..25` 收口。

## Next Queue

1. **优先收敛架构瘦身与原型验证（`AR-32` + `AR-22` / `TK-0`）**：
    - `TK-0`（手写 Zig 原型验证无新语法零拷贝转移与所有权对齐 Blood 内存/耗时/体积，[方案](../zx_take_ownership_transfer_plan.md)）；
    - `AR-32`（将 4 套 `48f / ~7,768L` 临时遍历器统一收敛回 `uniqueness/` 共享 IR 事实并保持 fail-closed）与 `AR-22`（下沉 15 组重名 `ast/*.zx` 与短组合子收敛 `455f / 49,609L` 运行时 AST 膨胀，压回 `smoke_stage1` 余量与体积）；
    - `BT-17` 收尾（`TK-1..4` 合流解决剩余 `diff_10k`/`nested_map_vec_mut`/`interner_100k`/`json_parse`/`hex_decode` RSS/延迟）与 `BT-12` / `BT-16` / `DX-42` / `DX-43` → `BT-13..25` → `BIR-0..4` / `GBIR-0..5`。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-6` → `AR-1..3` → `AR-8`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
