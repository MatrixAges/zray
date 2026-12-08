# Wave 184 收口记录（Tier 1 · 纯 `100x` 冷态耗时与 RSS 波 · `Phase B2` Part 11 `03d` 持久 `Resolve.base_index` 与 `06b` 连续 slab 打包）

> 基线：`96a4ace2f`（Wave 183 / `Phase B2` Part 10）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波子阶段探针剖析与已交付改动

1. **Step 0 & Step 1 探针剖析（已全部清除 `[PROBE]` 后还原并验证干净）**：
    - `03d_solver_done`（`728 ms`）：`03d1_before_coll=10ms`、`03d2_coll_done=70ms`、`03d3_solve_done=647ms`、`runSignatures=0ms`。在 `03d3` 内部共迭代 `15,304` 步（`call=604ms`、`act=8ms`、`refresh=13,938(4ms)`、`preserve=15,300(19ms)`），其中 **`phase FinalizeValidation`（`1,360` 次）与 `act Resolve`（`1,360` 次）独占 `563–568 ms`（占 `03d3` 93%）**。
    - `06b_funcs_done`（`706 ms`，`cur_rss` `+122 -> +205 MB`）：其中 `06b3a_pass1_jobs=680ms` 独占 `+83 MB` 增量。
    - 根因定位：[resolve/construct.rx](packages/compiler/src/rx/analysis/inference/resolve/construct.rx) 调用 [construct_type.rx](packages/compiler/src/zx/analysis/semantic/construct_type.rx) 时因 `Resolve.Session` 缺失 `base_index?: TypeHashIndex` 而未传入索引，导致 [host_lookup.zx](packages/compiler/src/zx/analysis/semantic/constructing/host_lookup.zx) 在每次求解解析节点时从零调用 `prepare([in.tables.base, previous])` 重建全量类型哈希索引；同时 `06b` `Frame.commit` 为 3,715 个非复用生成函数逐一在 `smp_allocator` 上分散堆分配源码缓冲，抬升末端峰值并增加缺页。
2. **Pilot 1（`06b_funcs_done` 批源码连续 Slab 打包）**：
    - 在 [cache.zig](packages/compiler/src/backends/zig/cache.zig) 新增 `Owner.slab`、`pack_sources`、`slab_arena`、`allocSlab`、`putSlabAt` 与 `freeSource`（`deinit`/`storeAt`/`completeWrites` 跳过 `.slab` 条目并由 `slab_arena` 整体回收）。
    - 在 [state.zig](packages/compiler/build/resident/state.zig) 仅对一次性冷构建（`self.request == null`）启用 `cache.pack_sources = true`。
    - 在 [modules.zig](packages/compiler/src/backends/zig/modules.zig) 中 `pack_sources` 开启时令 `Workers.init` / `RenderWorker.step` 使用 worker `arena`（`!direct_smp`），并将 `Frame.commit` 改为借用批内非复用源码后连续打包写入 `cache.allocSlab(total_new)`，消除 3,715 次分散 `smp_allocator` 堆分配：**`06b_funcs_done` `cur_rss` 由 `+205 MB` 降至 `+187–188 MB`（`-17 to -18 MB`，峰值不再越过 `03e`）、`07_write_done` 由 `+161 MB` 降至 `+147 MB`、`09_after_persist` 由 `+146 MB` 降至 `+132 MB`**。
3. **Pilot 2（持久化 `Resolve.Session.base_index` 并回写 `Graph.types.construction_index`）**：
    - 在 [resolve/model.zx](packages/compiler/src/rx/analysis/inference/resolve/model.zx) 引入 `Link` 与 `TypeHashIndex`，为 `Session` 新增 `base_index?: TypeHashIndex`、为 `Outcome` 新增 `refreshed?: TypeHashIndex` 与 `insertion?: Link`。
    - 在 [resolve/construct.rx](packages/compiler/src/rx/analysis/inference/resolve/construct.rx) 向 `construct_type` 透传 `base_index: $in.resolver.base_index`，并在 `Record` 返回分支回传 `refreshed` / `insertion`。
    - 在 [inference/types.zig](packages/compiler/src/rx/analysis/inference/types.zig) `Graph.init` 配置 `.index_allocator = memory.graph`（跟随 `workspace` 统一释放），在 `Resolution.Cursor.bind` 绑定 `base_index`，在 `Resolution.apply` 调用 `graph.types.construction_index.apply(...)` 并更新 `frame.view.base_index`；在 [constraints.zig](packages/compiler/src/rx/analysis/project/constraints.zig) `.Resolve` 中当 `publication != null or refreshed != null or insertion != null` 时同步刷新视图：将 **`03d_solver_done` 从 `721 ms` 骤降至 `141 ms`（`-580 ms`，5.1x 提速）**。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |      Wave 183 (`96a4ace2f`) |                  Wave 184 干净 `stage2` |                          变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | --------------------------: | --------------------------------------: | -----------------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        | `7.56s / 232 MB / 11.38 MB` |         **`6.76s / 227 MB / 11.38 MB`** | **`-0.80s` (`-10.6%`) wall / `-5 MB` `max_rss`** |
| `ZXC_PROFILE=1` 冷墙钟 / 独立冷 `main`                                            |           `6.15s` / `6.08s` |               **`5.51s`** / **`5.51s`** |        **`-0.64s` / `-0.57s`（创仓内冷跑新低）** |
| `03d_solver_done` / `infer`                                                       | `721 ms` / `2,752–2,775 ms` |         **`141 ms` / `2,182–2,187 ms`** |    **`-580 ms` (`5.1x` 03d) / `-570+ ms` infer** |
| `/usr/bin/time -l` `max_rss` / `footprint`（冷 `main`）                           |       `231.6 MB / 223.6 MB` | **`222.7–224.2 MB` / `214.5–222.5 MB`** |                  **`-7.4 to -8.9 MB` `max_rss`** |
| `page reclaims` / 指令数（冷 `main`）                                             |               `463,608` / — |       **`436,864–437,771`** / `388.04B` |                             **`-26k` (`-5.8%`)** |
| `06b_funcs_done` `cur_rss`                                                        |                   `+205 MB` |                           **`+188 MB`** |                                     **`-17 MB`** |

- **逐字节等价校验**：干净 `stage2` 在空 `out+cache` 下的 `main.json` 全量输出与 `96a4ace2f` 基线比对（排除 `.zxc-inputs` 自摘要后）零差异（`FINAL_DIFF_ZERO=PASS`）。
- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`main`（`5.51s / 224.2 MB`）、`execution`（`7.16s / 485.7 MB`，较 `8.63s` **`-1.47s / -17.0%`**）、`host`（`0.33s / 72.1 MB`）、`collections`（`0.19s / 60.4 MB`）、`growth`（`0.26s / 70.6 MB`）— **5/5 PASS**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — PASS。
    - `packages/cli` `zig build test` — PASS。
    - `packages/test` Batch A (`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-module-graphs`) 与 Batch B (`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts`) — ALL PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +109 -32 NET=+77`、`EFF_RX_ZX +10`、`MAX_SINGLE +39`、`unref=0`、`micro_wrap=0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦方向（继续 `100x` 冷态耗时与 RSS 攻关）

1. **`05c` 第 3/5/7/9 轮 `Settle` 全量重置消除（`~396 ms`）与 `03e`（`1,358 ms`）/ `03b`（`475 ms`）降耗**：
    - [prepare_summaries.rx](packages/genz/src/analysis/uniqueness/work/round/prepare_summaries.rx) 将全体活跃体的总结重置为全量后导致 `cold_revise` 令 `~11,577` 个访问重入（占 `237 + 3×53 = 396 ms`），下波优先推进增量保持已稳体摘要。
    - 前端 `03e_compile_done`（`1,358 ms`，主要在 `ahead.exec` / `pubZX`）、`03b_sigs_done`（`475 ms`）、`06b_funcs_done`（`704 ms`）与 `01_inputs_done`（`320 ms`）均有高回报压缩空间。
2. **冷态 RSS 进一步下压（`222–227 MB -> <= 150 MB`）与 `469` 共享模块去重**：
    - 重点拆解 `02a`–`03e`（`+177 -> +219 MB`）与 `05c`（`+172 -> +196 MB`）瞬时内存及 [todos_diagnosis.md](../../todos_diagnosis.md) 中 `execution` vs `main` `469` 共享模块去重与 `types.zig`/`types/`（`9.06 MB`）体积压缩。
