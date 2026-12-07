# Wave 174 收口记录（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · `Phase B2` Part 1 前端预取与混合编译内存治理）

> 基线：`77a1ab4e1`（Wave 173 / `Phase A2`）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1 -> Pilot 2 -> Pilot 3 分步实测推进）

1. **Pilot 1（BFS 边界并行 `.zx` 预取 + 移除 `ModuleResult.Indexed` 每模块 `ArenaAllocator` + `03a..03e` 探针）**：
    - `packages/compiler/src/zx/modules/parse_cache.zig`、`packages/compiler/src/rx/analysis/project/source_graph{,.zig,/collect.zig}`、`packages/compiler/src/zx/modules/project.zig`：将 `source_graph` 从全量预解析改为 `initPrefetch` + 按 BFS 层边界调用 `prefetchRows`（`prefetchSubset`），避免未达模块占用预取内存；`generate_parser.zig` 一次性输入 `arena` 改用 `page_allocator` 归还 OS 页。
    - `packages/compiler/src/zx/frontend/{module_result.zig,parse.zig}`：移除 `ModuleResult.Indexed` 的 per-module `std.heap.ArenaAllocator`（`owned_name` 并入 `syntax_arena`），仅报错分支按需创建诊断 `ArenaAllocator`。
    - `packages/compiler/src/rx/analysis/project.zig`：新增常驻 `ZXC_PROFILE=1` 细粒度标记（`03a_graph_done`..`03e_compile_done`）。
    - 实测：`02a_prefetch_done` 从 `+293 MB`（`note=183 MB`）降至 **`+212 MB`（`note=107 MB`，`-81 MB`）**；冷 `ZXC_PROFILE=1` 墙钟 `7.21s -> 6.86s`、`user 31.55s -> 29.41s`、`smoke_stage1.py` `562 -> 540 MB` / `bin 12.50 -> 11.20 MB`。
2. **Pilot 2（`SourceLinkPublication` scratch 泄漏与 `FunctionStorage.reserve` 翻倍 Bug 修复 + `mixed` 批/调度 arena 隔离）**：
    - `packages/core/src/{external_table,function_table}/storage.zig`：新增 `publishRowCopied` / `publishColumnsCopied` 深拷贝语义表切片与文本到持久化存储分配器。
    - `packages/compiler/src/zx/modules/{link/source/workflow/host.zig,artifact/nodes.zig,link/source.zig}`：将 `SourceLinkPublication` 的 `generated.executeCanonical` 移入局部 `exec_scratch` 并在循环末释放，且修复 `storage.reserve(owner.*, first + count)` 误传总量为 `count`。
    - `packages/compiler/src/rx/analysis/project/mixed{.zig,/ahead.zig}`：为 `Transaction.execute` 的 `batch` 与 `dispatch` 引入每步 64 KB 上限的独立复写 scratch arena，将 `ahead.items` 迁出持久化 `state.allocator`；`shared_generation.zig` 新增 `03_infer_done` 与 `03f_compact_done` Arena 容量打点（实测 `93 MB -> 32 MB`）。
    - 实测：`smoke_stage1.py` `max_rss` `540 MB -> 528 MB`；冷 `ZXC_PROFILE=1` `max_rss` `556 MB -> 539 MB`。
3. **Pilot 3（并发 `Analyzer` 解除每模块 `item.scratch` 持有与 `rx/analysis/program` 归还 OS 页）**：
    - `packages/compiler/src/zx/analysis/{analyzer/host/root.zig,analyze.zig}`：新增 `retain_body_scratch: bool = true`，使 `borrow_body` 与 `AnalysisPublishModule` 独立开关，让非保留场景仅拷贝精简体而不指向解析暂存区。
    - `packages/compiler/src/rx/analysis/project/mixed/{zx.zig,ahead.zig}`：`ahead.zig` 去除每模块 `PreparedZX.scratch`，改由每个工作线程复用 1 组 `zx_scratch`（`256 KB` 上限）和 `check_scratch`（`64 KB` 上限）并在每模块完成后立即复位；`ahead.arenas` 与 `state.scratch` 收紧至 `256 KB` 上限。
    - `packages/compiler/src/rx/analysis/program.zig`：`scratch_backing` 改用 `std.heap.page_allocator`。
    - 实测：`03e_compile_done` 峰值由 `+539 MB` 降至 **`+455 MB`（较 `+568 MB` 基线累计 `-113 MB`）**；冷 `ZXC_PROFILE=1` 峰值迁至 `05c_uniqueness_done` **`+501 MB`**（下一波 `Phase B2` Part 2 主攻）。

## 2. 实测对比、测试与门禁结果

| 指标（`stage1` · 冷 `main.json` · 空 `/tmp` `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |                   Wave 173 基线 |                Wave 174 Pilot 1 |                Wave 174 Pilot 2 |                         Wave 174 Pilot 3 (Full) |                                       变化 |
| --------------------------------------------------------------------------------------------------- | ------------------------------: | ------------------------------: | ------------------------------: | ----------------------------------------------: | -----------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                                          | `7.22s` / `562 MB` / `12.50 MB` | `8.27s` / `540 MB` / `11.20 MB` | `8.19s` / `528 MB` / `11.20 MB` | **`7.16s`–`8.14s` / `503–504 MB` / `11.20 MB`** |       **`-58 to -59 MB` / `-1.30 MB` bin** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`) / Retired Insns                                               |  `7.21s` / `31.55s` / `463.95B` |  `6.86s` / `29.41s` / `435.91B` |  `6.88s` / `29.36s` / `436.01B` |              **`6.84s` / `29.28s` / `435.86B`** | **`-0.37s` / `-2.27s` / `-28.1B (-6.0%)`** |
| `02a_prefetch_done` (`max_rss` / `note`)                                                            |            `+293 MB` / `183 MB` |            `+212 MB` / `107 MB` |            `+212 MB` / `107 MB` |                        **`+212 MB` / `107 MB`** |                    **`-81 MB` / `-76 MB`** |
| `03e_compile_done` (`max_rss`)                                                                      |                       `+568 MB` |                       `+556 MB` |                       `+539 MB` |                                   **`+455 MB`** |                              **`-113 MB`** |
| 全程 `max_rss`（`ZXC_PROFILE=1`）                                                                   |                        `568 MB` |                        `557 MB` |                        `539 MB` |                 **`501 MB` (`05c_uniqueness`)** |                               **`-67 MB`** |

- **Tier 1 测试矩阵**：`packages/compiler` `zig build test` 及 `packages/test` `test-slice-views`、`test-midend-opt`、`test-type-validation`、`test-standard-json`、`test-recursive-types`、`test-tagged-union`、`test-contracts` — 全部 PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +380/-93 NET=+287`、`SEED_NET=+0`、`entries=+0`、`ptrCast=+0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。
