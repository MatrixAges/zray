# Wave 606: `RSS-1a` 削平 `facts`/`basis` `parallelMap` 并发洪峰

**结论**：完成 `RSS-1a`（`04_prepare_done -> 05b_basis_joined` 峰值 RSS 从 `620 MB` 降至 `203 MB`，总峰值降 `-192 MB` / `-31.0%` 且墙钟耗时持平加快），三阶段自编译逐字节一致、`Debug -p0/-p4`、`cli`、`pkgs` 与 14 项 `packages/test` 套件全绿。

- **验证指标**：`w606-stage2 == w606-stage3` 逐字节一致（`17,465,840 B` / `16.66 MB`，vs `w605` `-16,448 B`，`SHA-256 1c46b825d6241950e8054e3218a493c0397e69a674af4402e207dd3770282760`）；3× 空载 `smoke_stage1.py` **`wall=10.51s / 10.53s / 10.51s`（avg `10.52s` vs `w605` `10.55s`）、`max_rss=428 / 429 / 427 MB`（avg `428 MB`，`-192 MB` / `-31.0%`）、`ast_check=PASS`、`STAGE1_SMOKE=PASS`**；直跑 `ZXC_PROFILE=1` `04->05a->05b` **`170 -> 203 -> 199 MB`**（`dt=473ms` vs `483ms`）、全程 **`10.44s / 427 MB`**；`Debug -p0/-p4`、`cli`、`pkgs` 与 14 项 `packages/test` 全绿。
- **核心改动**：
    - `arena_runtime` 与 `ParallelMap` 放置闭环：移除 `arena_runtime/declarations/methods/free/direct_guard.zx`，将 `chunk_size_cap` 调至 `16320` 对齐 16 KiB 页并修复 `inline_range` `<` 边界；打通 `placement_prefilter.zx` / `placement_candidate.zx` / `placement.zx` / `cross_arena.zx` 对 `TransformKind.ParallelMap` 局部 `zx_scratch_allocator` 放置及空列表豁免，并在 `workers/exit.zx` 保留 `function_requests` 与 `comparisons`。
    - 脱离上提与活跃收敛：`facts/sources/collect.zx`、`uniqueness/flow/solve/{run_layer,visit_body,apply_layer}.zx`（删 `fixpoint_detach.zx`）与 `heap/{defs,model,provenance,scan_calls}.zx` 将 `copy(...)` 脱离上提至 `parallelMap` lambda 并收敛活跃定义表，使每轮 prove/visit 临时内存由 worker `scratch.reset(65536)` 当场回卷。
    - 无锁 `Part`/`Basis` 释放与测试回归：`zx/function_analysis/generated.zig` 与 `zx/uniqueness/basis.zig` 使用单线程 `zx.Arena` 并保留 `parts[1..4]` 早保留即释放；补齐 `m2b_parallel_map_test.zig` `M2-b(9)` 回归并修正 `M2-b(1)` 过时括号断言；同步合入 `DX-49` 与工作区模块路径前缀规划文档。
- **diff 摘要**：晋升 `w606-stage3` 为新基线并清理旧产物，全部 `.zx/.rx <= 360L`、零新增越界；下一步按 `HANDOFF.md` 推进 `RSS-1b`（压低前端 `02a->03d->03e` `396–415 MB` 峰值）。
