# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w572-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,288 B`, `-Dgenerated-partitions=4` 默认；完成 `DX-30` Phase 2、`DX-32` 零拷贝 `.cap = 0` COW 与 `test-function-updates` 352/352、`AR-29`/`AR-7`/`AR-31`)
- **SHA-256**: `ad6cf4f88d1db2e4924d9fa5e429d89ab97c14e7210b575a94354c1a2e797172`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-572.md](waves/wave-572.md)：完成 `DX-30` Phase 2（统一 `std:bytes/scan` `buildLineOffsets` + `lint/policy/const.zx` SSOT）、`DX-32` 零拷贝 `.cap = 0` COW 共享降级与热路径去别名（`snapshot_alias_bit = 16`、多平面 `transfers`、`slot_origin` `intersectPaths` DAG 记忆化、`trace_return` 超限 fail-closed，`test-function-updates` **352/352**、`returns_test` **156/156**、`dx46` **14/14**）与 `AR-29`/`AR-7`/`AR-31` 文档精简；冷态三阶段 `stage2 == stage3` 逐字节一致晋升 `w572-stage3`（`14.28 MB`），空闲隔离 3× `smoke_stage1.py` **`11.84s / 11.74s / 11.89s`**（均值 **`11.82s`**，峰值 RSS **`595–638 MB`**），`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS`。

## Next Queue

1. **紧随 `w572-stage3` 的健全性与零拷贝底座波（`plan-573`，`CODEX_DELEGATION=on`）**：
    - `DX-33`：全仓静态分析与求解器递归上限统一（`core/src/const.zx` `max_recursion_depth = 128`、清除 `empty_walk.zx`/`hash_type.zx`/`name.zx`/`yield_all_enter.zx`/`call.zx`/`step_expr.zx`/`type_walk.zx` 等全部 fail-open 静默截断，补超深递归负例）；
    - `DX-34`：补齐同文件私有辅助函数切片参数 `.with(...)` 唯一/原地降级与 `borrowed-param-cow-copy` 诊断（清理全仓 15 处隐式拷拷贝与 `slot_origin`/`trace_return` 重复小数组转 `Map`/`Set` 样板，并收口 `render.zig:158-180` 精确溢出错误码与 `buildLineOffsets` 单次分配，将 `smoke_stage1.py` RSS 压回 `~420 MB`）。
2. **纯工具链速赢与语言体验专项（免混入删 Zig 迁移）**：
    - `ML-1..2`（`match` 冗余比较与同主体收敛 Lint）+ `FM-1..2`（格式化器短容器自动折叠修复）+ `EX-1..3`（`const expression` 列表语法 + `stage0` 晋升 + 折行二元 Lint）；
    - `BT-1..21`（Blood 借鉴能力与硬件布局/27 项基准性能专项，按 `BT-16`/`BT-17`/`BT-14`/`BT-15` 等高杠杆顺序推进）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14` 评估；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
