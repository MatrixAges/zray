# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w623-stage3/bin/zxc-bootstrap`（`17,847,088 B` / `17.02 MB`, `SHA-256 6126d2740ec6bdf6fe7567fd85f6ac4ca21fc76dcc105371c6ea3fa9f609e67a`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-623.md](waves/wave-623.md)：完整闭环 `[x] DX-60`——`lint/source/{entry.rx,first_edit.zx}` 落地 7 类零堆分配 `.rodata` `spacing` 分类诊断并补齐 `groups_test.zig`/`cli_test.ts` 全覆盖，`cz1` 非琐碎内嵌用例迁出为 `fixtures/cz1/*.zx` 纳入 `format:zray` 并输出 `line:col`，`reserve_buffer.zx` 改用 `@memcpy` 配合 `program_needs_mem.zx` + 单文件 `build_abi_input.zx` 可达根收集使非字节 `u64[]` push 彻底消除冗余 `copyBytes*` 与 `use_simd`；`stage2 == stage3` 一致（`17.02 MB`），3× 空载 `smoke_stage1.py` `10.86s avg / 267.7 MB avg`，生产 Zig 净改 `+0/-0`。

## Next Queue

1. **`CZ-4` / `CZ-3` / `CZ-6` 极简生成收口**：
    - `CZ-4`：按需裁剪死 `val_* = Slice(...)` 与 `pub fn Slice`、`zx.Arena`、`copyBytesFixed/Large` 及未调用 `pub fn call`（冲刺 `alloc_churn_mixed <= 12 KB`）。
    - `CZ-3`：清除栈内只读变量冗余装箱与出口死结构拼装，冲刺 `CZ-6` `main <= 18 MB`。
2. **构建速度与统一布局主线（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，配合 `MVS-5..7` 统一 24B ABI 并解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
