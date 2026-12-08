# Wave 183 收口记录（Tier 1 · 纯 `100x` 冷态耗时与构图去重波 · `Phase B2` Part 10 单趟 `source_graph` 去重、`03e` 并发扩窗与 `05c` 轮次池复用）

> 基线：`a01ce2f40`（Wave 182 / `Phase B2` Part 9）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波子阶段探针剖析与已交付改动

1. **Step 0 子阶段耗时精确定位（已全部清除 `[PROBE]` 后还原并验证干净）**：
    - `03e_compile_done`（`1,688 ms`）：含 `247` 次并行窗屏障；`ahead=1,278 ms`（`collect=0ms`、`prefetch=191ms`、`prepZX=8ms` / 4,654 模块、`prepRX=0ms` / 617 模块、`exec=1,069ms`），`pubZX=303ms`、`linkRX=68ms`、`fbZX=17ms`、`fbRX=19ms`。
    - `05c_uniqueness_done`（`1,567 ms`）：`Settle` 每轮固定 `189` 批、`12,361` 原始访问，其中第 `3/5/7/9` 轮分别消耗 `237ms` 与 `3 × 53ms`（因 `PrepareSummaries` 重置总结为全量导致 `cold_revise` 令 `~11,577` 个活跃访问重入，`reuse=43–44ms`）；`Demand #4/#6/#8/#10` 各跑 `19` 批（`4,595` 原始扫描仅服务 `417/5/3/2` 个活跃体）。
2. **Pilot 1（消除 [shared_generation.zig](packages/compiler/build/shared_generation.zig) 与 [project.zig](packages/compiler/src/rx/analysis/project.zig) `source_graph` 双次构图）**：
    - 在 [project.zig](packages/compiler/src/rx/analysis/project.zig) 新增 `Options.select_reachable_rx` 与 `Derivation.compactReachableRx()`（沿可达拓扑序筛选 RX 模块并重映射边索引、`order`、`additional_roots`、resident `source_dependencies` 与重建 `paths` 索引），在 [module.zig](packages/compiler/src/rx/analysis/module.zig) `Contract` 新增 `analyzed_rx_modules`，移除 [shared_generation.zig](packages/compiler/build/shared_generation.zig) 中冗余的首次全量 `source_graph.build` 预扫（`02a_prefetch_done` 由 2 次降为 1 次，`02_graph_done` 消失；非增量冷首跑 `infer` 耗时立减 `-61 ms`，全 `3,715` 个 `funcs/` 文件与类型契约完全一致，仅因消除 `include_rx_modules` 全 RX 根注入使 `abi_0e`/`abi_2b` 中 `std:encoding`/`std:os`/`std:float` 三个命名空间顺序趋于自然拓扑序）。
3. **Pilot 2（`03e_compile_done` 持久化工作线程 scratch 与扩窗消屏障）**：
    - 在 [ahead.zig](packages/compiler/src/rx/analysis/project/mixed/ahead.zig) 将原本每轮每线程重建销毁的 `zx_scratches` 与 `check_scratches` 提升为 `Ahead` 持久复用字段（消除约 ~3,000 次 `page_allocator` mmap/munmap 系统调用），并收紧窗口清理保留上限（`arenas` `256 -> 128 << 10`，`bindings` `1 MB -> 256 << 10`）。
    - 在 [preview.zx](packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx) 将并发行窗上限由 `workers * 2`（24 模块/窗）提升至 `workers * 8`（96 模块/窗），大幅减少并行栅栏同步等待：**`03e_compile_done` 由 `1,673–1,739 ms` 降至 `1,373 ms`（`-300 to -366 ms`，`-18–21%`）**。
4. **Pilot 3（`05c` 轮次 `Round` 临时 Arena 复用、启动期不变队列剪枝与空被调快路径）**：
    - 在 [driver.zig](packages/genz/src/zx/uniqueness/program/driver.zig) `Round` 上持久化 `work_scratch` 与 `reuse_scratch`（取代每批 `visitBatch` 销毁重建一对 `page_allocator` Arena，全仓库每批次零内核 mmap/munmap），收紧 `BeginRound` `step_arenas`/`batch_arenas` 初始上限（`512/256 -> 128/64 << 10`），并在 `Round.open` 启动时为 `.Settle`/`.Demand` 预剪 `queued` 中已知 `unchanged` 的体。
    - 在 [visits.zig](packages/genz/src/zx/uniqueness/program/visits.zig) `visits.batch` 中为 `reuse_alloc` 套用 4 KB `BufferFirstAllocator` 并仅在容量非零时重置 `reuse_scratch`；在 `Reuse.apply` 增加 `kind == .settled and memo == null and source.passed.callees.len == 0` 零 facade 快路径（产出逐字节零差异）。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |        Wave 182 (`a01ce2f40`) |            Wave 183 干净 `stage2` |                     变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | ----------------------------: | --------------------------------: | ------------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        |   `7.66s / 230 MB / 11.38 MB` |   **`7.56s / 232 MB / 11.38 MB`** |                           **`-0.10s` wall** |
| `ZXC_PROFILE=1` 冷墙钟（及无探针独立 `main` 跑）                                  |       `6.55s` (`w183b 6.35s`) | **`6.15s`**（独立跑 **`6.08s`**） | **`-0.40s`（vs `6.55s` 创仓内冷跑新纪录）** |
| `infer` / `03e_compile_done`                                                      | `3,078 ms` / `1,673–1,739 ms` | **`2,752–2,775 ms` / `1,373 ms`** |       **`-303 to -326 ms` (`-18–21%` 03e)** |
| 全程 `/usr/bin/time -l` `max_rss` / `footprint`                                   |       `231.14 MB / 223.36 MB` |             `231.6 MB / 223.6 MB` |                       `+0.4 MB`（基本持平） |
| `page reclaims` / `sys`                                                           |           `509,032` / `2.86s` |           **`463,608` / `2.61s`** |          **`-45,424` (`-8.9%`) / `-0.25s`** |

- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`main`（`6.08s / 231.3 MB`）、`execution`（`8.63s / 485.7 MB`）、`host`（`0.32s / 72.1 MB`）、`collections`（`0.18s / 60.7 MB`）、`growth`（`0.25s / 70.5 MB`）— **5/5 PASS**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — `COMPILER_TEST=PASS`。
    - `packages/cli` `zig build test` — `CLI_TEST=PASS`。
    - `packages/test` Batch A (`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-module-graphs`) 与 Batch B (`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts`) — `TEST_BATCH_A_PASS`、`TEST_BATCH_B_PASS`。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +217 -60 NET=+157`、`EFF_RX_ZX +0`、`unref=0`、`micro_wrap=0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦方向（继续 `100x` 冷态耗时与 RSS 攻关）

1. **`05c` 第 3/5/7/9 轮 `Settle` 全量重建清除与 `03d_solver_done` / `03b_sigs_done` 降耗**：
    - 本波探针实证 `Settle` 第 `3/5/7/9` 轮消耗 `237 + 3×53 = 396 ms` 的根因在于 [prepare_summaries.rx](packages/genz/src/analysis/uniqueness/work/round/prepare_summaries.rx) 将全体活跃体的总结重置为 `All` 后，[driver.zig](packages/genz/src/zx/uniqueness/program/driver.zig) 的 `cold_revise` 将 `~11,577` 个访问全部重新标脏；针对性保留已稳体 / 增量追踪已增长子图可再砍 `300+ ms`。
    - 前端 `03d_solver_done`（`748 ms`，单线程 `constraints.Solver.run`）与 `03b_sigs_done`（`468 ms`）及 `03e` `publishZX`（`303 ms`）/ `prefetchSlice`（`191 ms`）仍有大块压缩空间。
2. **冷态峰值 `06b_funcs_done`（`+231 MB` / `706 ms`）与 `469` 共享模块去重**：
    - 下波可同步拆解 `06b_funcs_done` 最高 RSS 峰值并推进 [todos_diagnosis.md](../../todos_diagnosis.md) 中 `execution` vs `main` `469` 共享模块重复分析-发射及 `types.zig`/`types/`（`9.06 MB`）压缩，向冷态 `<= 150 MB / <= 3–4s` 跃迁。
