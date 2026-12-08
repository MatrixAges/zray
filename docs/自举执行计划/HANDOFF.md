# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 10 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 7.56s`（较 `7.66s` `-0.10s`）/ `max_rss = 232 MB` / `bin = 11.38 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1 /usr/bin/time -l`（空 `out+cache`）：**`6.15s real`**（独立冷 `main` **`6.08s real`**，较 `6.55s` `-0.40s` 创仓内冷跑新纪录）、`2.61s sys`（`-0.25s`）、`463,608 page reclaims`（`-45,424 / -8.9%`）、`max_rss = 231.6 MB`（`242,876,416 B`）、`peak memory footprint = 223.6 MB`。
    - 分阶段显著收益：`03e_compile_done` 由 `1,673–1,739 ms` 降至 **`1,373 ms`（`-300 to -366 ms`）**，`infer` 由 `3,078 ms` 降至 **`2,752–2,775 ms`**，`02a_prefetch_done` 由 2 次降为 1 次（`02_graph_done` 清零）。
    - 全 5 清单（`main 6.08s`、`execution 8.63s`、`host 0.32s`、`collections 0.18s`、`growth 0.25s`）、`packages/compiler` 与 `packages/cli` 单测、`packages/test` 10 套定向套（含 `test-module-graphs`）全绿。

## 2. 本波已完结项（`100x Phase B2` Part 10）

1. **消除 `shared_generation.zig` 与 `project.zig` `source_graph` 双次构图**：[project.zig](packages/compiler/src/rx/analysis/project.zig) 新增 `Options.select_reachable_rx` 与 `compactReachableRx()`（单趟按拓扑序筛出可达 RX 并重映射图与索引），[shared_generation.zig](packages/compiler/build/shared_generation.zig) 移除首趟冗余 `source_graph.build`。
2. **`03e_compile_done` 持久 worker scratch 与扩窗消屏障**：[mixed/ahead.zig](packages/compiler/src/rx/analysis/project/mixed/ahead.zig) 持久化 `zx_scratches`/`check_scratches` 消除 ~3,000 次 `page_allocator` mmap/munmap，并将 [preview.zx](packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx) 并行窗上限从 `workers * 2` 扩至 `workers * 8`。
3. **`05c` 轮次池复用与空被调快路径**：[driver.zig](packages/genz/src/zx/uniqueness/program/driver.zig) 在 `Round` 上持久化 `work_scratch`/`reuse_scratch`、收紧 `BeginRound` 初始限额并在 `Round.open` 预剪 `unchanged` 队列；[visits.zig](packages/genz/src/zx/uniqueness/program/visits.zig) `visits.batch` 加 4 KB 栈前缓冲与零被调 `Reuse.apply` 快路径。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 11 -> `Phase C1+C2`）

1. **`05c` 第 3/5/7/9 轮重置消解与前端 `03d`/`03b`/`03e` 进一步降耗（当前 `6.08–6.15s / 231 MB -> <= 3–4s / <= 150 MB`）**：
    - 本波探针已实证 `05c1` 第 `3/5/7/9` 轮（`237 + 3×53 = 396 ms`）因 `prepare_summaries.rx` 全量重置总结触发全量重入；消除无谓全量重置可再省 `300+ ms`。
    - 主攻 `03d_solver_done`（`748 ms`，单线程 `constraints.Solver.run`）、`03b_sigs_done`（`468 ms`）、`03e` `publishZX`（`303 ms`）/ `prefetchSlice`（`191 ms`）。
2. **`06b_funcs_done`（`+231 MB` 最高峰 / `706 ms`）降峰 + `469` 共享模块去重 + `types.zig` 压缩**：
    - 继续完成 [todos_diagnosis.md](../../todos_diagnosis.md) 中 `execution` vs `main` `469` 共享模块去重与 `types.zig`/`types/`（`9.06 MB`）压缩，达标后推进 `Phase C1+C2` -> `S4-A2b` -> `S4-B1` -> `S4-D4`。
    - 当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
