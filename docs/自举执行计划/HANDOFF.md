# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w612-stage3/bin/zxc-bootstrap`（`17,565,392 B` / `16.75 MB`, `SHA-256 caab4f0dd5dfabbce6095e490db347ca7a67ab4f3fe577475e12d1246d7373c6`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-612.md](waves/wave-612.md)：修复分片 `NamespaceType` 下 `errReturn` 检测（`ebN: 11,990 -> 0`、`errReturn = 12,008`）、在降级期消除同类型整数字面量 `@as` 与常量移位包装（`@as( 64,780 -> 51,685` / `-20.2%`、`main/part_{0..3}/functions.zig` `26.57 MB`）、启用 `zx_shape_*` 结构去重与 `zx.mem` 四能力 IR 按需裁剪（`blake3`/`alloc_churn` `.abi.zig` 各 `-19.4 KB`）并清零 3 项未引用条目（`unref=0`）；`stage2 == stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.47s`（优于 `w611` `10.48s`）、`max_rss=268.3 MB`**，全部核心测试与门禁全绿。

## Next Queue

1. **轻量诊断与结构消减收尾（`CZ-3` 死捕获/死`.@"0"` 块 + `CZ-4` 纯值 `typ/val/viw` 三合一 / `growth` 细化裁剪 + `DX-53`）**：
    - `CZ-3` 清理 `.@"0"` 未折叠块、`iteration` 只读指针死重赋及 `analysis/{capture,iteration,collections}/` 死捕获元组；`CZ-4` 合并无切片 `typ/val/viw`、收口 `zxArena*` 虚表及按需裁剪 `growth`；`DX-53` 拆分 `executeCanonical` 草稿区压降 `03e` 峰值。
2. **构建速度下一跳与统一布局（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片 + `CZ-5/6`）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，随后 `BS-3` 解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
