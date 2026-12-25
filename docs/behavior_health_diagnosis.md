# 行为健康诊断

- **最新更新时间**：`2026-12-25 17:03`
- **当前状态**：**健康 / 无阻断止损项（附 1 项在途 `w618` 缓存旁路提醒与 1 项 `(g)` 根因待办 `DX-58`）**（活跃会话正在正常执行 `w618` 第 1 批定向回归测试，**勿打断当前验证**；在后续收尾或清理轮按 `docs/todos_self_hosted.md` 中的 `DX-58` 收口即可）。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核验概况（15:03–17:03）

- **交付与运行**：近 2 小时完成 `w616`（`50fab7b02`）与 `w617`（`60ae66e9a`，已彻底清零 15:03 登记的 `DX-57` 全部前缀猜测与 `Compact`/`Readable` 分叉），`w618` 已通过 `test-cz1`（44/44）并正在运行第 1 批回归套件；8/8 个 `codex-worker` 子会话已显式清理；零多余 worktree、零残留 `--serve` 或孤儿 `zig` 进程。
- **性能与内存曲线**：`w616` 空载 `smoke_stage1.py` `10.50s / 267.0 MB`，`w617` `10.53s / 264-275 MB`（`16.89 MB`），`w618-stage1` 单跑 `10.54s / 266 MB`（`rss_curve -3MB/-1.0%`）；`w617` 曾因合并 `test-cz1` 与 4 套件触发 1 次 `OOM_GUARD`（`8590.5 MB > 8192 MB`），后续已拆分运行。
- **磁盘缓存提示**：`packages/test/.zig-cache` 已由 `16G` 增至 **`25G`**（`o/` `18G`），`packages/compiler/.zig-cache` 已由 `2.0G` 增至 **`8.3G`**（`z/` `4.6G`、`o/` `2.9G`），收尾时建议顺手按清理规范瘦身。

## 2. 非阻塞提醒与 `(g)` 根因待办（已登记 `DX-58`，不打断在途测试）

1. **`modules.zig:350` `.types` 生成缓存静默旁路**：`packages/compiler/src/backends/zig/modules.zig:105` 无条件设置 `batch.reachable_functions = graph.needed`，而 `modules.zig:350` 在 `unit == .types and self.reachable_functions != null` 时直接调用 `TypeBundle.renderWithDepsWithReachable`，完全绕过 `store.fetchRendered` / `RenderCache.put`；同时 `cache.zig:793-856` 的 `.types` 指纹 `Input` 未包含 `reachable_functions`。建议在 `w618` 提交前或紧随清理轮接入指纹并恢复缓存读写，同时核查收敛 `reachable_functions.zx`（71L）的重复 BFS 回退。
2. **`vector_runtime` 10 个同构 `emit_*.rx` 微包装文件**：`packages/genz/src/analysis/vector_runtime/emit_{splat,load16,unary,binary,compare,eql,select,reduce,get,reflect}.rx`（13–23L）均为同一 `<If><Return $in/></If><Call/><Return/>` 样板，根因是 `packages/compiler/src/rx/steps.zig:94-98,121` 与 `rules/RX开发约定.md:176` 缺条件直通能力。零新语法方案为收敛进单 ZX 分派器或各步骤内早退并删除 10 个微包装文件；若考虑扩展 RX `<Call when={...}>` 等公开语法，**必须标注待用户确认后启动实现**。
