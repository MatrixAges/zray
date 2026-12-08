# Wave 180 收口记录（Tier 1 · 纯 `100x` 冷态 RSS 波 · `Phase B2` Part 7 语法块生命周期释放与前端/分析 COW 与帧分配消除）

> 基线：`8c6a27c86`（Wave 179 / `Phase B2` Part 6）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1 + Pilot 2a/2b/2c/2d 全数通过）

1. **Pilot 1（语法树生命周期释放与滑动窗口并发预取）**：
    - [parse_cache.zig](packages/compiler/src/zx/modules/parse_cache.zig) 在 `Entry.releaseSyntax()` 释放 AST 但仍有 `self.chunk != null` 时保留源文本（免去一次性重解析重复计算 SHA-256），并新增 `prefetchSlice` 供外部控制窗口长度。
    - [project.zig](packages/compiler/src/rx/analysis/project.zig) 在 `03b_sigs_done` 完成后（`history == null and bulk_syntax`）立即释放语法库存；[mixed/ahead.zig](packages/compiler/src/rx/analysis/project/mixed/ahead.zig) 与 [mixed.zig](packages/compiler/src/rx/analysis/project/mixed.zig) 按工作窗口驱逐旧语法并并行预取下一窗口 `.zx` 候选。
    - 效果：消除 `03c`–`03e` 常驻语法树峰值（`03e_compile_done` `max_rss` 从 `+289 MB` 压至 **`+209 MB`（`-80 MB`）**），从而暴露出原本被 `289 MB` 顶棚遮盖的 `04_prepare_done`（`+278 MB`）与 `05a_facts_done`（`+288 MB`）两座瞬时峰值。
2. **Pilot 2a & 2b（`inline/expression/copy`、`state/*`、`types/layout` 与 `prepare_scratch` 消峰）**：
    - 重构 [packages/genz/src/analysis/inline/expression/copy.zx](packages/genz/src/analysis/inline/expression/copy.zx) 及 `copy/{literal,match,object}.zx`，新增内聚模块 [copy/composite.zx](packages/genz/src/analysis/inline/expression/copy/composite.zx)，移除 `base = { table: in.target, metadata }` 与无条件 `copyLiteral({ ...base })`，消除 `Expressions` 上 40 处 `zx_weaken` / 135 处 `.cap = 0` COW 复制：**`04_prepare_done` `dt` 从 `53 ms` 降至 `36 ms`（`-32%`），`max_rss` 稳于 `+209 MB`（`+180 MB` 峰值完全清零）**。
    - 扁平化 `state/{small_value_table,records,has_list,row_storage,queries/build}.zx`（配内聚 [queries/encode.zx](packages/genz/src/analysis/state/queries/encode.zx)）及 `types/layout.zx` 嵌套循环，并在 [packages/genz/src/zx/uniqueness/ahead.zig](packages/genz/src/zx/uniqueness/ahead.zig) `Pool.forget()` 中调用 `_ = worker.prepare_scratch.reset(.free_all);`。
3. **Pilot 2c（`duplicates.zx` 与 `grown_table.zx` 扁平单循环原地化）**：
    - 将 [duplicates.zx](packages/genz/src/analysis/state/duplicates.zx) 原 4 层嵌套循环压平为单个状态机 `loop`（消除 `seen` `u64[]` 与 `boxed` `bool[]` 跨层传参导致的无条件 `allocator.dupe`），并扁平化 [grown_table.zx](packages/genz/src/analysis/state/grown_table.zx) 内层指针回溯循环。
4. **Pilot 2d（`analysis/bounds/` 零堆分配热路径 — 彻底打平 `05a_facts_done` `248 MB` 瞬时峰值）**：
    - 通过短暂 `SizeHist` 探针（已干净回退）精确定位 `05a_facts_done` `FunctionFacts` `scratch` `arena_cap=248 MB` 源自 `size=320 B`（`8 × @sizeOf(Frame)`）多达 **`357,512` 次（`109 MB`）** `Frame[]` 分配（`bounds/` 每条表达式/语句均通过 `push_*` 返回新建 `Frame[]`）。
    - 物理删除 `bounds/{push_block,push_checkpoint,push_cond,push_expr,step_branch_expr}.zx` 等 5 个小分配助推器；新增纯标量分发 [simple_stmt.zx](packages/genz/src/analysis/bounds/simple_stmt.zx) 与 [simple_expr.zx](packages/genz/src/analysis/bounds/simple_expr.zx)，将 `Scope` 绑定展开并入 [step_expr.zx](packages/genz/src/analysis/bounds/step_expr.zx) 并从 [model.zx](packages/genz/src/analysis/bounds/model.zx) 移除 `ScopeStep`，[step_block.zx](packages/genz/src/analysis/bounds/step_block.zx) 与 [prove.zx](packages/genz/src/analysis/bounds/prove.zx) 直接复用主栈 `s.frames` 就地推进热路径：**`05a_facts_done` `max_rss` 从 `+288 MB` 暴降至 `+209 MB`（`-79 MB`），`00_start` 至 `06_types_done` 全流程 `max_rss <= +225 MB`**。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |   Wave 179 基线 (`8c6a27c86`) |            Wave 180 干净 `stage2` |                              变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | ----------------------------: | --------------------------------: | ---------------------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        |   `7.84s / 291 MB / 11.35 MB` |   **`7.85s / 278 MB / 11.36 MB`** |                       **`-13 MB max_rss` (`-4.5%`)** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`)                                             |              `6.58s / 28.35s` |                  `6.72s / 29.12s` | `+0.14s` wall / `428.74B` 指令（波动受后端暴露峰值） |
| 全程 `/usr/bin/time -l` `max_rss`                                                 | `289.14 MB` (`303,185,920 B`) | **`277.83 MB` (`291,323,904 B`)** |                            **`-11.31 MB` (`-3.9%`)** |
| `peak memory footprint`                                                           | `284.59 MB` (`298,419,448 B`) | **`269.77 MB` (`282,871,752 B`)** |                            **`-14.82 MB` (`-5.2%`)** |
| `03e_compile_done` `max_rss`                                                      |                     `+289 MB` |                     **`+209 MB`** |                                       **`-80 MB`!!** |
| `04_prepare_done` `dt` / `max_rss`                                                |              `+53ms / +278MB` |             **`+36ms / +209 MB`** |                     **`-17ms` / `-180 MB` 尖峰归零** |
| `05a_facts_done` `dt` / `max_rss`                                                 |             `+349ms / +288MB` |            **`+272ms / +209 MB`** |                             **`-77ms` / `-79 MB`!!** |
| `06_types_done` 前最高 `max_rss`                                                  |                     `+289 MB` |                     **`+225 MB`** |                                       **`-64 MB`!!** |

> 注：前端与 `05a` 全数降至 `<= 225 MB` 后，末段此前被遮挡的两处瞬时尖峰已暴露为下一波独占靶点：**`06b_funcs_done`（`+247 MB`）** 与 **`07_write_done`（`+277 MB`）**。

- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`collections`、`growth`、`host`、`execution`（`infer 4932ms, emit 3473ms, write 347ms`）、`main`（`infer 3113ms, emit 2895ms, write 310ms`）— **5/5 PASS**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — PASS。
    - `packages/cli` `zig build test` — PASS。
    - `packages/test` 目标套：`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts` — 全部 PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +44 -1`、`EFF_RX_ZX +284`、`new_files=4`、`unref=0`、`micro_wrap=0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦方向（继续 `100x` 冷态 RSS 与冷墙钟攻关）

1. **首攻已暴露的末段双峰（压平全局冷 `max_rss` 至 `<= 225 MB` 甚至 `< 200 MB`）**：
    - 剖析并消除 `06b_funcs_done`（`cur +201 -> max +247 MB`）与并行写盘/生成段 `07_write_done`（`cur +161 -> max +277 MB`）的瞬时峰值。
2. **构图去重与 `02a` / `05c` / `03e` 降耗时降峰**：
    - 查明 `shared_generation.zig` + `project.zig` 两次 `source_graph.build`、`02a_prefetch_done` `note=97MB`（`+110 MB` 增量）与 `analyzed.arena`（`93 -> 32 MB`），以及 `05c1_settle_done`（`~1,863 ms` 全 `05c`）/`03e`（`~1,716 ms`）/`03d`（`~745 ms`）热路径，将冷 `main` 推向 `<= 3–4s` / `<= 150 MB`。
