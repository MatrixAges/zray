# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w614-stage3/bin/zxc-bootstrap`（`17,631,872 B` / `16.82 MB`, `SHA-256 52f109a92d13db5bca529e1272634476a3d200aab7645142502c6b018a0f900c`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-614.md](waves/wave-614.md)：打通 `E.Tuple` `S.Discard` 拍平、精确配对死捕获定义省略与 `_ = &state_N.field.*;` 折叠（`main/part_{0..3}/functions.zig` **`427,463 L`**、`-13,207 L`，`block_N:` **`22,171 -> 17,997`**、`discard_as` **`1,299 -> 22`**、`borrow_discard` **`4,256 -> 0`**）；落地 `val_aliases_abi`/`view_aliases_abi`、IR 驱动 `vector_runtime` 裁剪与 `mem_runtime` 清理；`stage2 == stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.43s` / `max_rss=268.7 MB`（低点 `265 MB`）**，全量测试与仓规全绿。

## Next Queue

1. **`DX-53` + `CZ-4` 分片 `typ_*` 直出路由 + `CZ-5` 短名与格式双态**：
    - `DX-53` 拆分 `generated.executeCanonical` 瞬时草稿区压降 `03e` 峰值；`CZ-4` 令 `types/shared/decide.zx` 在 `val_aliases_abi` 成立时直接路由 `typ_YYYY`，消除 `main/types/abi_*.zig` 1,314 行跨分片转发别名；`CZ-5` 推进 `v0/o0/s0` 安全短名与 `--zig-format`。
2. **构建速度下一跳与统一布局（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片 + `CZ-6`）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，随后 `BS-3` 解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
