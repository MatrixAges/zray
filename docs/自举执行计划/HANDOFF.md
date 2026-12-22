# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w567-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,256 B`, `-Dgenerated-partitions=4` 默认；完成 `AR-17`/`DX-22` + `DX-27`：`TypeMerge` `delta_index`、线性 `StateBlock` 压平、`genz` 多字段原地循环状态复用、共享裸标识符丢弃原语与 `Batch A` 8/8 清零)
- **SHA-256**: `14e157f6f719097e24ecaf52fd20f330a9212c3516c70242ca12835d38812373`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-567.md](waves/wave-567.md)：完成 `AR-17`（`DX-22`）与 `DX-27`——补齐 `TypeMerge` `delta_index`/桶链早退与 `rx/analysis/inference/expr/` 活跃 `row: 0` 清零，落地线性 `StateBlock` 压平与 `genz` 多字段/全字段原地循环状态复用，新增共享原语 `discard_operand.zx` 统一收口裸标识符丢弃并清零 `Batch A` 8/8 全部失败；冷态三阶段逐字节不动点晋升 `w567-stage3`（`14.28 MB`），空闲 3× `smoke_stage1.py` **`11.27s / 11.26s / 11.44s`**（均值 **`11.32s`**，比 `w566` 快 `0.21s`，峰值 RSS **`428–432 MB`**），`Batch A` 8/8、`test-dx123`（14/14）、`test-generators-cursor`、`test-ownership-contracts`（152/152）、`test-zc-zero-copy`（Debug/ReleaseSafe）、`test-verification`（113/113）、`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS` 全绿。

## Next Queue

1. **优先完成下一批独立编译器零拷贝与栈帧优化波（`CODEX_DELEGATION=on`，先建 `plan-568.md`，严守 `AR-31`）**：
    - `DX-26` + `AR-8`（`.omit`/`.pick` 只读零拷贝下推 + 表达式级 `Match`/`UnionMatch` `reference_storage` 块级收口与调试栈帧缩减，拉开与 `12.0s` 红线的性能余量）；
    - 随后依次推进 `AR-15`/`DX-24`（特判清零）、`AR-1..3`（前端所有权诊断前移）及剩余 `AR-*` P1/P2 项。
2. **随后继续推进全部剩余自举迁移主线直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` + `CB-3`。
