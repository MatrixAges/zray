# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 11 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 6.76s`（较 `7.56s` `-0.80s`）/ `max_rss = 227 MB`（较 `232 MB` `-5 MB`）/ `bin = 11.38 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1 /usr/bin/time -l`（空 `out+cache`）：**`5.51s real`**（独立冷 `main` 同为 **`5.51s real`**，较 `6.08s` **`-0.57s`** 再创仓内冷跑新低）、`2.59s sys`、`436,864–437,771 page reclaims`、`max_rss = 222.7–224.2 MB`、`peak memory footprint = 214.5–222.5 MB`，输出与基线逐字节零差异（`FINAL_DIFF_ZERO=PASS`）。
    - 分阶段显著收益：`03d_solver_done` 由 `721 ms` 降至 **`141 ms`（`-580 ms`，5.1x 提速）**，`infer` 由 `2,752–2,775 ms` 降至 **`2,182–2,187 ms`**，`06b_funcs_done` `cur_rss` 由 `+205 MB` 降至 **`+188 MB`（`-17 MB`）**。
    - 全 5 清单（`main 5.51s`、`execution 7.16s` 较 `8.63s` **`-1.47s`**、`host 0.33s`、`collections 0.19s`、`growth 0.26s`）、`packages/compiler` 与 `packages/cli` 单测、`packages/test` 10 套定向套（含 `test-module-graphs`）全绿。

## 2. 本波已完结项（`100x Phase B2` Part 11）

1. **`03d_solver_done` 持久化 `Resolve.Session.base_index`（5.1x 提速）**：
    - 在 [resolve/model.zx](packages/compiler/src/rx/analysis/inference/resolve/model.zx) 与 [resolve/construct.rx](packages/compiler/src/rx/analysis/inference/resolve/construct.rx) 为 `Resolve.Session`/`Outcome` 引入并透传 `base_index` / `refreshed` / `insertion`，在 [inference/types.zig](packages/compiler/src/rx/analysis/inference/types.zig) `Graph.Resolution.apply` 持久化回写 `graph.types.construction_index`（以 `memory.graph` 作为 `index_allocator`）并刷新 `frame.view.base_index`（[constraints.zig](packages/compiler/src/rx/analysis/project/constraints.zig) 同步刷新视图），彻底消除 `constructing/host_lookup.zx` 每次解析节点从零重建全表哈希索引。
2. **`06b_funcs_done` 批源码连续 Slab 打包（`-17 MB` 末端峰值）**：
    - 在 [cache.zig](packages/compiler/src/backends/zig/cache.zig)、[state.zig](packages/compiler/build/resident/state.zig) 与 [modules.zig](packages/compiler/src/backends/zig/modules.zig) 为一次性冷构建开启 `pack_sources`：render worker 改用可回收 worker `arena`，`Frame.commit` 将批内非复用源码连续写入 `slab_arena`（`Owner.slab`），消除 3,715 次分散 `smp_allocator` 堆分配。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 12 -> `Phase C1+C2`）

1. **`05c` 第 3/5/7/9 轮 `Settle` 全量重置消解（`~396 ms`）与 `03e` / `03b` / `06b` / `01` 降耗（当前 `5.51s / 223–227 MB -> <= 3s / <= 150 MB`）**：
    - [prepare_summaries.rx](packages/genz/src/analysis/uniqueness/work/round/prepare_summaries.rx) 将全体活跃体总结重置为全量后触发 `cold_revise` 令 `~11,577` 个访问重入（`237 + 3×53 = 396 ms`）；消除无谓全量重置并增量保留已稳体摘要可直削数百毫秒。
    - 同步剖析 `03e_compile_done`（`1,358 ms`）、`06b_funcs_done`（`704 ms`）、`03b_sigs_done`（`475 ms`）与 `01_inputs_done`（`320 ms`）的热点与内存峰值（`02a`–`03e` `+177..+219 MB`、`05c` `+172..+196 MB`）。
2. **完成 `469` 共享模块去重 + `types.zig` 压缩 + `Phase C1+C2` -> `S4-A2b` -> `S4-B1` -> `S4-D4`**：
    - 手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
