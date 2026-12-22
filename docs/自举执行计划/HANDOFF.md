# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w566-stage3/bin/zxc-bootstrap` (`14.24 MB`, `14,929,280 B`, `-Dgenerated-partitions=4` 默认；完成 `SH-0` + `SH-2.1` + `DX-23(2)` + `AR-27` 纯 RX/ZX `genz` 代码生成驱动迁移，物理删除 28 个过渡 `.zig` 文件及全部非 `std` `mutable_opaque` 与 `execution_host` 跨分区钩子)
- **SHA-256**: `b5c8587431f6a54d84c4379d0fd29a97f6baf1ee0b4c34b5d20e3fb44d2fc0ba`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，派发 `.zx`/`.rx` 任务首部要求先读并遵循根目录 `SKILL.md`，未显式 `/swarm` 不调 `swarm`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-566.md](waves/wave-566.md)：完成 `SH-0`、`SH-2.1`、`DX-23(2)` 与 `AR-27`——基于 `EmitState`（`AstLog` + `TypeCache` + `LowerState`）落地纯 RX/ZX 表达式/函数体/模块代码生成驱动并物理删除 28 个 `genz`/`execution_host` 过渡 `.zig` 文件（`PROD_ZIG NET -4,897L`、全仓非 `std` `mutable_opaque == 0`），同步在 `genz` 通用层面落地块级 `reference_storage`、入口只读借用与多层嵌套 `callThread` 字段原地直写并将 `smoke_stage1.py` 从 `21.42s` 压降至 **`11.38s / 11.53s / 11.67s`**（均值 **`11.53s`**、峰值 RSS **`439–440 MB`**），晋升冷态 `ReleaseSmall` 三阶段逐字节不动点 `w566-stage3`（`14.24 MB`），`Debug`/`ReleaseSafe` `test-zc-zero-copy`（24/24）与全量测试矩阵、lint、`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS` 全绿。

## Next Queue

1. **优先完成独立编译器/诊断修复波（严守 `AR-31` 与删 Zig 迁移分离，先建 `plan-567.md`）**：
    - `DX-26`（`.omit`/`.pick` 只读零拷贝下推 + 表达式级 `Match`/`UnionMatch` `reference_storage` 块级收口，衔接 `AR-8`）与 `AR-17`/`DX-22`（`TypeMerge` `delta_index`/桶链早退、线性 `StateBlock` 压平、`Batch A` 两处既有红灯）；
    - 随后依次完成 `AR-15`/`DX-24`（特判清零）、`AR-1..3`（前端所有权诊断前移）及剩余 `AR-*` P1/P2 项。
2. **随后继续推进全部剩余自举迁移主线直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` + `CB-3`。
