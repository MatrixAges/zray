# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w617-stage3/bin/zxc-bootstrap`（`17,714,576 B` / `16.89 MB`, `SHA-256 b7418ad83e8d172f43e60036807551cbc59e3c64e5190224ae95f4e999052571`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-617.md](waves/wave-617.md)：完成 `[x] DX-57`（零生产 `.zig` 改动，`PROD_ZIG=+0/-0`），清零 `genz/src/printer/` 全部名称前缀猜测、`in.compact` AST 分叉与 `"ovslzitrd"`/`"fromSlice"`/`"view"` 硬编码判定，新增 `Statements.variable_synthetic` 与 `Expressions.{call_kind, block_synthetic}` 结构化列并拆小贴顶文件（最长 `270 L`）；`main` 总 `.zig` **`25.76 -> 25.65 MB`**、`part_0..3/functions.zig` **`22.32 -> 22.20 MB`**（`loop_seed_N=0`、`operand_N=268->22`），`stage2 == stage3` 逐字节一致，同台空载 `smoke_stage1.py` `10.53s / 264 MB`（`w616-stage3` `10.53s / 267 MB`）零回退，`test-cz1` `39/39` 与全量测试全绿。

## Next Queue

1. **峰值内存深度拆峰与紧凑生成闭环（`DX-53` + `CZ-3`/`CZ-4`/`CZ-6`）**：
    - `DX-53` 分离 `generated.executeCanonical` 瞬时草稿区与长寿 `output.analysis` 输出区，压降大结构体展开模块（`03e` `302–305 MB`）峰值；
    - `CZ-4` 按需裁剪 `alloc_churn_mixed` 冗余 `Arena`/Slice 与未使用 `pub fn call`（`.zig + .abi.zig` `<= 12 KB`）、`CZ-3` 补齐冗余装箱/死重赋清理、`CZ-6` 全量闭环。
2. **构建速度下一跳与统一布局（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，随后 `BS-3` 解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
