# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w613-stage3/bin/zxc-bootstrap`（`17,598,528 B` / `16.78 MB`, `SHA-256 b852d6bec1bd3247301770bc21a321e507b83448dfe33bb536293bbf10054c11`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-613.md](waves/wave-613.md)：外提 `zxArena*` 至 `zx_abi.zx.Arena.stdAllocator`、落地 `growth/declarations` 四档 IR 按需裁剪并联动 `zx.mem.copy`（`blake3_16mb` `abi.zig` **`42,018 -> 21,587 B` / `-48.6%`**、`alloc_churn_mixed` `abi.zig` **`53,900 -> 48,431 B`**），并在 `simplify/` 放行 `S.Assignment` 块拍平（`block_N:` `22,559 -> 22,171`）、同型初始化内联与死捕获省略；`stage2 == stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.39s`（优于 `w612` `10.47s`）、`max_rss=266.3 MB`（优于 `w612` `268.3 MB`）**，全量测试与门禁全绿。

## Next Queue

1. **轻量诊断与结构消减收尾（`DX-53` + `CZ-4` 纯值 `typ/val/viw` 三合一 & `Arena` 按需裁剪 + `CZ-3` 循环死重赋/`.@"0"`/死捕获深度消减）**：
    - `DX-53` 拆分 `generated.executeCanonical` 瞬时草稿区压降 `03e` 峰值（当前 `302 MB`）；`CZ-4` 合并无切片纯值 `typ/val/viw`、按需裁剪 `Arena`/清理 `program_needs_mem.zx:18-24,102` 冗余字段；`CZ-3` 排查 `main` 剩余 `discard_as=1,299`、循环 `_ = &state.*;` 死重赋与 `.@"0"` 块。
2. **构建速度下一跳与统一布局（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片 + `CZ-5/6`）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，随后 `BS-3` 解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
