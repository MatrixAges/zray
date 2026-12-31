# Plan 606 (Revised): `RSS-1a` — 削平 `04_prepare_done -> 05b_basis_joined` `+450 MB` 并发洪峰（零耗时退化）

> **关联任务**：[todos_self_hosted.md](../../todos_self_hosted.md) `RSS-1a`（独立执行方案：[zx_rss_optimal_execution_plan.md](../../zx_rss_optimal_execution_plan.md) §3.1）
> **基线 `stage0`**：`.zig-cache/verification-tmp/w605-stage3/bin/zxc-bootstrap`（`16.67 MB` / `17,482,288 B`, SHA-256 `f3b654ea17e8021739c96d2e24090883a390c60b81380a1481b85a203a59142b`；空载 `smoke_stage1.py` `10.50s / 621MB`、`10.56s / 620MB`）

## 实证根因修订说明

1. `w606-stage2` 出现 6s 空转争抢、`execution` 超时与 `main` `InternalOverflow` 的根因已查清：`PartArena`/`BasisArena` 误接了无跨区地址校验的 `zx_abi.zx.Arena`（跨区指针触发 `free_heads` / `LargeNode` 污染与 `direct_head` 线性遍历锁竞争）；改回线程无锁 `zx.Arena`（`packages/core/src/memory/arena.zig`）即可根除并保持 `Part` 分批即释。同时去除 `arena_runtime` 中死路径 `direct_guard.zx`、`chunk_size_cap` 改为 `16320` 对齐单页、`inline_range` 修复 `<` 边界。
2. `04_prepare_done -> 05b_basis_joined` 原先暴冲 `+450 MB` 的根因已确认：`sources/collect.zx` 与 `run_layer.zx` 两条 `parallelMap` 链路均发射了 `_ = zx_scratch_allocator;`，因 `placement_candidate.zx` 排除了 `TransformKind.ParallelMap` 区域，且 `collectOne` / `visitBody -> fixpointDetach` 把 `copy(...)` 藏在子调用内导致调用点逃逸；放开 `ParallelMap` 区域的局部 `zx_scratch_allocator` 放置并把 `copy(...)` 上提到 lambda / 循环体内后，每项 prove/visit 临时内存均可由 worker 每步 `scratch.reset(65536)` 当场回卷。

## 并发执行轨道（严格互斥 `--owns`）

- [x] **Track A (`w606-tA-arena-pm-placement`)**：`arena_runtime` 修复与 `ParallelMap` 局部 `zx_scratch_allocator` 放置
    - `--owns`: `packages/genz/src/analysis/arena_runtime`, `packages/genz/src/analysis/uniqueness/order/placement`, `packages/genz/src/analysis/uniqueness/order/placement_candidate.zx`
    - 要点：
        1. `arena_runtime/declarations/methods/free/free.zx` 移除 `directGuard`（`is_large` 分支直接分派 `lg`/`sm`），物理删除 `free/direct_guard.zx`。
        2. `arena_runtime/const.zx` 将 `chunk_size_cap` 从 `16384` 调至 `16320`（`64B header + 16320 = 16384`）。
        3. `arena_runtime/declarations/methods/inline_range.zx` 将 `le_limit` 改为 `<`（`O.Less`）。
        4. `placement_prefilter.zx` 与 `placement_candidate.zx` 允许 `TransformKind.ParallelMap` 作为合法局部区域（使仅含 `parallelMap` 的纯函数也能触发 `has_scope = true` 并启用 worker `zx_scratch_allocator` 放置）；并在 `expressions/driver/workers/exit.zx` 退出 worker 时保留 `function_requests` 与 `comparisons`，确保单文件模式下 `parallelMap`/`sort`/`task` 内调用的私有辅助函数不丢失声明。
        5. `placement/placement.zx` 将 `ParallelMap` 站点标记 `sites[row] = false`（映射为 `__zx_pm_work_*` 内的 `zx_scratch_allocator`），并避免污染外层 `Iteration` 的 `nestedScopes` 与 `iterations`。
        6. `placement/cross_arena.zx` 修正 `ExpressionKind.List => expressions.rhs[row].is_not_zero`，使空静态列表 `[]` 不阻断 `zx_scratch_allocator`。

- [x] **Track B (`w606-tB-pm-detach-and-revert-abi`)**：`sources/collect.zx` 与 `flow/solve` 脱离上提 + 回退 `host/bindings` `zx_abi` 导出（保留已有 `heap/` 与 `apply_layer.zx` 成果）
    - `--owns`: `packages/genz/src/analysis/facts/sources/collect.zx`, `packages/genz/src/analysis/uniqueness/flow/solve`, `packages/genz/src/analysis/host/bindings`
    - 要点：
        1. `facts/sources/collect.zx`：`collectOne` 重命名为 `collectRow` 并直接返回 `finish(walk(started))`；在 `parallelMap` 块式 lambda 与小函数顺序循环体内内联执行 `copy(row.names)` / `copy(row.callees)`。
        2. `flow/solve/visit_body.zx` + `run_layer.zx`：移除 `fixpointDetach` 导入并物理删除 `fixpoint_detach.zx`，将 `changed/hit/memo` 脱离复制上提到 `run_layer.zx` 的 `parallelMap` 块式 lambda 及 `< 16` 顺序循环体中。
        3. 还原 `host/bindings/{const.zx,reexports/surface.zx}` 至 `HEAD`（移除 `abi_name` / `zx_abi` 重导出）。
    - 已就位（保留）：`heap/{defs,model,provenance,scan_calls}.zx`、`flow/solve/apply_layer.zx`。

- [x] **Track C (`w606-tC-zx-arena-and-test`)**：`Part.arena`/`Basis.create` 切回线程无锁 `zx.Arena` + 补齐 `M2-b(9)` 回归测试
    - `--owns`: `packages/genz/src/zx/function_analysis/generated.zig`, `packages/genz/src/zx/uniqueness/basis.zig`, `packages/test/tests/ergonomics/m2b_parallel_map_test.zig`
    - 要点：
        1. `zx/function_analysis/generated.zig`：移除 `PartArena` `@hasDecl(..., "zx_abi")` 分支，直接使用 `zx.Arena`（保留 `parts[1..4]` 早保留即释放与 `errs.groups` 深拷贝）。
        2. `zx/uniqueness/basis.zig`：移除 `BasisArena` 分支，直接用 `zx.Arena.init(std.heap.page_allocator)`。
        3. `packages/test/tests/ergonomics/m2b_parallel_map_test.zig`：新增 `M2-b(9)` 验证 `parallelMap` 块式 lambda 内调用分配辅助函数并用 `copy(...)` 脱离时不再发射 `_ = zx_scratch_allocator;`，而是将 `zx_scratch_allocator` 传入辅助函数且端到端运行一致。

## 主控串行验收清单

- [x] `audit_wave.py --base HEAD --wave-gate --check-serve` 返回 `AUDIT=PASS`（`unref == 0`、`.zx/.rx <= 360L`、零新增越界）
- [x] 三阶段自编译 `w606-stage1`、`w606-stage2`、`w606-stage3`（`ReleaseSmall -Dgenerated-partitions=4`）全绿，核实 `w606-stage2` 中 `main` 与 `execution` 的 `__zx_pm_work_0` 均传递 `zx_scratch_allocator`，且 `w606-stage2 == w606-stage3` 逐字节一致
- [x] 3× 严格空闲 `ZXC_PROFILE=1` + `smoke_stage1.py` A/B 对照 `w605-stage3`：`04 -> 05b` 峰值 `<= 240 MB`、总峰值明显下降且**墙钟耗时持平或更快**、`ast_check=PASS`
- [x] `Debug -Dgenerated-partitions=0`/`4`（`-j4`）、`cli`、`pkgs` 与 `packages/test` 核心套件（含 `m2b_parallel_map`、`test-bt17`、`test-rt-debug`、`test-ownership-contracts`、`test-zc-zero-copy` 等）全绿
- [x] 产物清理、`.cleanup-keep` 晋升、`todos_self_hosted.md` `RSS-1a` 勾选 `[x]`、`wave-606.md` / `HANDOFF.md` 更新与英文 `feat(...)` 全量提交推送完成
