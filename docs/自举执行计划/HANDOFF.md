# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w678b-stage3/bin/zxc-bootstrap`（`16,017,376 B` / `15.28 MiB`, `-Dgenerated-partitions=0`, `SHA-256 a929e54853894e4e06b114127ef3b009fdfa0e2ccbe33df86dc28f964d00fe25`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-678.md](waves/wave-678.md)：完成 `[x] DX-90`（`zxc lint` 全链路单趟收集并稳定排序输出全部样式与命名违规、单文件与 `--semantic` 均全绿、`none.zx:27` 补强 `: T?`/守卫建议、`test_verdict/codec.zx` & `test_runner/render.zx` 迁至 `std:json` 并物理删除零引用 `cli/profile/json_escape.zx`、`w678b-stage3` 三阶段不动点 + 3× 冒烟全过）。

## Next Queue

1. **`plan-679`（`[ ] DX-89`）**：收缩 `packages/genz/src/analysis/json_codec/` `ast/` 碎片并统一迁移至共享 `@runtime_ast/mut` 组合子（回压引导器体积与 `smoke_stage1` 耗时）+ 迁移 `crypto_blake3_core.zig:541` 内联测试块。
2. **后续队列**：`[ ] DX-86` / `[ ] DX-87` / `[ ] DX-84` 余项 → `BT-13, BT-15..20, BT-25..29` / `SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
