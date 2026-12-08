# Wave 178 收口记录（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · `Phase B2` Part 5 一次性前端/压缩 Arena 及时释放、Split 源零复制与 `inline/run` 线性化）

> 基线：`751685552`（Wave 177 / `Phase B2` Part 4）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1 -> Pilot 2 -> Pilot 3 -> Clean 收口）

1. **Pilot 1（一次性构建前端内存提前清零 + `library_arena` 早释放）**：
    - [resident/files.zig](packages/compiler/build/resident/files.zig)、[resident/state.zig](packages/compiler/build/resident/state.zig)、[resident/service.zig](packages/compiler/build/resident/service.zig)：新增 `Resident.initOneShot()` 与 `Files.text_arena`（`page_allocator` 页级 Arena，使一次性模式读取的 ~9,500 份文件正文在分析结束时整块 `munmap` 退回操作系统而不滞留于 `c_allocator`；经试点对照保持 `Resident.modules` 使用 `gpa`，避免 `page_allocator` 为 ~1,500 个 RX XML `ArenaAllocator` 分配 16 KiB 碎页导致 `+35 MB` 逆增）；新增 `Resident.releaseOneShotFrontend()` 完整释放 `parse_cache`、`modules` 与 `files`。
    - [generate_parser.zig](packages/compiler/build/generate_parser.zig) 与 [shared_generation.zig](packages/compiler/build/shared_generation.zig)：一次性模式下提取独立 `one_shot_inputs` 与仅含元数据/`path`/`version`（零 `.source`/`.digest`）的最小 `FinalizeStage`（`cloneFinalizeStage`），在 `03f_compact_done` 释放 `parse_cache`、`modules`、`files` 与 `one_shot_inputs`，并在 `emitLibraryFilesCachedConcurrentWith` 返回 `bundle` 后立即释放 `32 MB` `library_arena`（不跨越 `cache.startWriting()` / `tree.write()`）。
2. **Pilot 2（消除 `04_prepare_done` `+206 MB` 内联状态 COW 峰值）**：
    - [packages/genz/src/analysis/inline/run.zx](packages/genz/src/analysis/inline/run.zx)：提取 `remaining_frames = current.frames.pop()[0]` 并将逐字段回写改为 `current = match frame.op { ... }` 直接线性状态传递。
    - [packages/genz/src/analysis/inline/rebuild.zx](packages/genz/src/analysis/inline/rebuild.zx)：将每步 `.concat([Discard, Map])` 临时 2 元素数组改为链式 `.push(...)[0].push(...)[0]`。
3. **Pilot 3（消降仅存峰 `03e_compile_done` 与 `01_inputs_done` / `02a_prefetch_done` 前置水位）**：
    - [generate_parser.zig](packages/compiler/build/generate_parser.zig)：一次性模式下 `prepareInputs`、`materializeInterfaces` 与 `digests` 改用 `owned` 复制短路径/包名，并从 `resident.files.entries` 零拷贝借用文件正文，从而在进入 `01_inputs_done` 与 `generation.run(...)` **之前** 立即释放 `generate_parser.zig` `arena`（清理 `stage1..stage3` `catalog`/编排临时数据，`01_inputs_done` `cur_rss` 由 `+95 MB` 降至 `+61 MB`）。
    - [packages/compiler/src/zx/frontend/parse.zig](packages/compiler/src/zx/frontend/parse.zig) 与 [packages/compiler/src/zx/modules/parse_cache.zig](packages/compiler/src/zx/modules/parse_cache.zig)：`parseAnalysisModuleSplit` 启用 `comptime borrow_source = true` 直接借用常驻期间更长的 `self.sources[row].source`（修复 `Work.fill` 未命中分支原传临时 `miss.source` 指针，改传 `self.sources[row].source`）；同步验证 `.omit_comments = true` 会破坏 `document_check` 对注释的检查而按实保留 `.omit_comments = false`。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |  Wave 177 基线 (`751685552`) | Wave 178 干净 `stage2`（新代码自生成效应） |              变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | ---------------------------: | -----------------------------------------: | -----------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        |  `7.94s / 356 MB / 11.38 MB` |            **`7.94s / 291 MB / 11.36 MB`** | **`-65 MB` max_rss, `-0.02 MB` bin** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`) / `peak footprint`                          |  `6.63s / 28.72s / 343.7 MB` |            **`6.92s / 29.11s / 290.8 MB`** |             **`-52.9 MB` footprint** |
| `01_inputs_done` `cur_rss`                                                        |                     `+93 MB` |                               **`+61 MB`** |                         **`-32 MB`** |
| `02a_prefetch_done` `cur_rss` / `note`                                            |            `+212 MB / 107MB` |                       **`+171 MB / 97MB`** |              **`-41 MB` / `-10 MB`** |
| `03e_compile_done` `max_rss` / `cur_rss`                                          |          `+335 MB / +199 MB` |                    **`+283 MB / +166 MB`** |              **`-52 MB` / `-33 MB`** |
| `03f_compact_done` `cur_rss`                                                      |                    `+135 MB` |                               **`+86 MB`** |                         **`-49 MB`** |
| `04_prepare_done` `max_rss` / `cur_rss`                                           |          `+341 MB / +146 MB` |                     **`+286 MB / +97 MB`** |         **`-55 MB`（瞬间峰值消除）** |
| `05c3_plan_done` / `06b_funcs_done` `cur_rss`                                     |          `+271 MB / +251 MB` |                    **`+221 MB / +202 MB`** |              **`-50 MB` / `-49 MB`** |
| `07_write_done` `max_rss` / `cur_rss`                                             |          `+351 MB / +235 MB` |                    **`+298 MB / +161 MB`** |              **`-53 MB` / `-74 MB`** |
| 全程 `/usr/bin/time -l` `max_rss`                                                 | `351.6 MB` (`368,721,920 B`) |          **`298.75 MB` (`313,262,080 B`)** |            **`-52.9 MB` (`-15.0%`)** |

- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`collections`、`growth`、`host`、`execution`（`infer 4720ms, emit 3633ms, write 347ms`）、`main`（`infer 2939ms, emit 3028ms, write 583ms`）— **5/5 PASS**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — PASS。
    - `packages/cli` `zig build test` — PASS。
    - `packages/test` 目标套：`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts` — 全部 PASS。（备注：`test-runtime` 内 `test-predicate-order` 存在 `Stage 2B-3` 历史遗留按值/指针测试契约不匹配；`test-standard-fs` 存在已登记基线红灯 `fs/metadata_test.zig`，均与本波无关并留待后续专项清零。）
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +216 -43 NET=+173`、`EFF_RX_ZX -5`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`unref=0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦方向（`100x` 冷墙钟与亚 200 MB RSS 攻关）

1. **冷墙钟第一梯队（当前 `6.92s` = 前端 `2.94s` + 后端 `3.07s` + 写入 `0.58s`）**：
    - `05c1_settle_done` 首轮 **`1,157 ms`**（整个 `05c` 合计 `~1,850 ms`）与 `05a_facts_done` `346 ms`、`06b_funcs_done` `674 ms`。
    - `03e_compile_done` **`1,533 ms`**（含 `ownership/ir/references.zx` 全表循环）与 `03d_solver_done` `747 ms`、`03b_sigs_done` `466 ms`。
    - `02_graph_done` / `source_graph.build` 连续执行两次导致重复遍历与 `02a_prefetch_done` 二次触发。
2. **冷 RSS 剩余主水位（当前 `291 MB` / `298.75 MB`）**：
    - `02a_prefetch_done`（`SyntaxChunk` `97 MB`，总增量 `+110 MB`）、`03e_compile_done` 峰值（`+283 MB`）与 `07_write_done` 瞬时峰值（`cur +161 MB -> max +298 MB`）。
