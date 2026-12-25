# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w611-stage3/bin/zxc-bootstrap`（`17,532,224 B` / `16.72 MB`, `SHA-256 930f8e7fde80d6148bd81901feb29fd70f1ef9b1916c5c69f2bd5149dfcd3439`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-611.md](waves/wave-611.md)：完成 `DX-54`（`BS-1a` 三处 Zig 去重、删除 `partition_memory.zig`、净减 `-234 L`）、`DX-48`（单分区 `types` **`9.96 -> 2.36 MB`**、`-76.3%`）+ `type_shards` 扫描提速、`CZ-3`/`CZ-2`/`CZ-5`（`StructType` 解除阻塞 + `.view()` + 无陷阱运算 + `ErrorValue` 去 `@as` + 紧排运算，`functions.zig` `-77,960 L`）、`DX-55`/`DX-56` 收口及有状态入口 `zx_exec_arena` 悬垂修复；`stage2 == stage3` 逐字节一致（`16.72 MB`），3× 空载 `smoke_stage1.py` **`wall=10.48s`、`max_rss=265.0 MB`（新低）**，`test-state`（120/120）、`test-standard-resources` 与全部核心回归全绿。

## Next Queue

1. **轻量诊断与结构消减（`DX-53` + `CZ-3` 死捕获 + `CZ-4` `.abi.zig` 摇树 / `typ-val-viw` 三合一）**：
    - `CZ-3` 清扫 `analysis/{capture,iteration,collections}/` 死捕获元组；`CZ-4` 按符号可达剪枝 `.abi.zig`、合并纯值 `typ/val/viw` 与 `zx_shape` 去重；`DX-53` 拆分 `executeCanonical` 草稿区压降 `03e` 峰值。
2. **构建速度下一跳与统一布局（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片 + `CZ-5/6`）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，随后 `BS-3` 解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
