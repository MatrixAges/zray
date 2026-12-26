# 行为健康诊断

- **最新更新时间**：`2026-12-25 19:07`
- **当前状态**：**健康 / 无阻断止损项（附 1 项磁盘缓存清理提醒与 1 项 `(g)` 根因待办 `DX-59`）**（活跃会话已完成 `w618` 与 `w619` 验收、提交与推送并刚进入下一轮规划，**无需打断**；请在规划下一轮 `CZ-4` 收口时优先纳入 [docs/todos_self_hosted.md](todos_self_hosted.md) 中的 `DX-59`）。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核验概况（17:03–19:03）

- **交付与运行**：近 2 小时完成 `w618`（`bda113ab8`，清零 `DX-53` 与 `DX-58`）与 `w619`（`c07ebe80e`，推进 `CZ-4`/`CZ-3` 并修复 `library.zig` `file_imports` 单入口漏传 `entries.roots[0]`），远端已同步、工作区干净；本周期 0 次 OOM、0 次超时、2/2 批 6 个 `codex-worker` 全部显式清理；零多余 worktree、零残留 `--serve` 或孤儿 `zig` 进程。
- **性能与内存曲线**：`w618-stage3` 3× 空载 `smoke_stage1.py` `10.62s avg / 266.3 MB avg`（`16.94 MB`），`w619-stage3` 3× 空载 `10.61s avg / 268.3 MB avg`（`16.96 MB`，`stage2 == stage3` 逐字节一致），曲线平稳无爬坡。
- **磁盘缓存提示**：`packages/test/.zig-cache` 仍为 **`24G`**（`o/` `18G`、`bootstrap-functions/` `2.3G`），`packages/compiler/.zig-cache` 由 `8.3G` 增至 **`8.8G`**（`z/` `5.0G`、`o/` `3.0G`），根 `.zig-cache` `4.2G`，合计约 **`37G`**；收尾阶段建议按清理规范瘦身。

## 2. 非阻塞提醒与 `(g)` 根因待办（已登记 `DX-59`）

1. **`collectRootTypes` 手写 Zig 与 `.types` 指纹重复计算/弱哈希**：`packages/genz/src/zx/modules.zig:263-319` 新增 56L 纯 IR 表遍历手写 Zig，后续应下沉至 `genz/src/analysis/` 的纯 ZX 模块；`runtime_needs.zx:153-173` 在 `.types` 指纹路径重复执行 `reachableTypes` 并以 64 位 FNV-1a 截断 `bool[]` 掩码，应改为与 `fingerprint/types_bundle/state.zx` 一致地直接喂入 BLAKE3；同时统一 `library.zig:178` 与 `193` 两处 `prune_unreachable_types`/`prune_types` 判断口径。
2. **`mem_runtime` 拷贝门控过粗**：`program_needs_mem.zx:69-74` 在 `has_growth` 为真时无条件置 `copy = true`，需按 `growth.copy` 与实际调用点细化（配合 `CZ-4` 将 `alloc_churn_mixed` 真实 `abi.zig` 由修复后的 `37,737 B` 继续压向目标值）。
3. **`aliases.zx:214` 移除 `listViewDiffers` 回归核查**：请补充“内联结构体列表且元素自身含 `List` 字段（非 `<State>` 存储）”的端到端测试，确认 `view_aliases_abi` 下 `typ_*` 与 `val_*.view()` 字段元素类型严格一致。
