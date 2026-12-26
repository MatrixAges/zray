# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w620-stage3/bin/zxc-bootstrap`（`17,830,528 B` / `17.00 MB`, `SHA-256 cdb2df96643a4584d1be6fa40f300707f0244fee0870d94e54421b0c3331b8f4`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-620.md](waves/wave-620.md)：落地 `CZ-3`（省略同型构造及具体右值 `typ_*`/`val_*` 注解、字段链 `.view()` 别名内联、字面量 `@as`/`ptr[@intCast(lit)]` 简化，令 `main` `23.65 -> 22.51 MB`、`typed_const` `-48.6%`、`view_binds` `-80.4%`、`@as` `-20.8%`）与 `CZ-4`（`update_needs` `Object` 传环跟踪与 `reachable_kinds` 运行期筛选，令 `alloc_churn_mixed` `abi.zig 37,737 -> 26,675 B` 仅留 `drop`）；`stage2 == stage3` 一致，3× 空载 `smoke_stage1.py` `10.57s avg / 269.0 MB avg`，`test-cz1` `50/50` 与全包验证全绿。

## Next Queue

1. **优先收口 `DX-59` 与 `CZ-4` / `CZ-3` / `CZ-6` 极简生成收口**：
    - `DX-59`：`collectRootTypes` 下沉至纯 ZX、`.types` 指纹一致直接喂 BLAKE3、细化 `program_needs_mem` `copy` 门控并补内联嵌套列表视图测试；协同 `CZ-4` 按需裁剪 `Arena`/Slice、`copyBytesFixed/Large` 与未调用 `pub fn call`（冲刺 `alloc_churn_mixed <= 12 KB`）及 `CZ-6` 全量闭环。
2. **构建速度与统一布局主线（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，配合 `MVS-5..7` 统一 24B ABI 并解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
