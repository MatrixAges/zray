# Wave 177 收口记录（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · `Phase B2` Part 4 `03e_compile_done` 装箱列式表与 Analyzer 线性度治理）

> 基线：`c08ef9ba0`（Wave 176 / `Phase B2` Part 3）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1b -> Pilot 2b -> Pilot 2c -> Pilot 2d -> Clean 收口）

1. **Pilot 2b（`genz/analysis/state/duplicates.zx` 紧凑列式表去装箱：7 字段 `Kind.Object` 上限）**：
    - 根因：`AllocProbe` 在 `promote.zx` 实测确认 `03e_compile_done` 中 `89%`（`54 MB / 61 MB`、`87 MB` `zx_scratch` 峰值）来自 `Analyzer` `Local` 内 `Expressions`（7 字段，`44 MB`）与 `Symbols`（5 字段，`10 MB`）被 `duplicates.zx` 向下 BFS 无条件标为 `boxed = true`（`.cap = 0`），导致每次追加退化为 $O(N^2)$ `zxReserveExclusive` 整表复制；若不设上限放行全部 `has_list` 子对象则会把 23–37 字段的 `AstStatements`/`AstExpressions`/`Control`/`AstForms` 拆包，引发 `+1.66 MB` 二进制膨胀。
    - 修复：在 [duplicates.zx](packages/genz/src/analysis/state/duplicates.zx) 的向下 BFS 扩展中保留 `has_list[idx] && kind == Kind.Object && field_count <= 7` 为非装箱（放行 `Expressions`、`Symbols` 等紧凑列式容器，`Local` 生成为 `value_*`；大表继续保持装箱，二进制体积几乎零增加）。
2. **Pilot 1b & 2c（消除 `Analyzer` 主遍历链路中的 `StructUpdate` / `arm_capacity` `zx_weaken_*` 归零）**：
    - [expressions/traversal/calls/enter.zx](packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/enter.zx) 与 [expressions/traversal/enter.zx](packages/compiler/src/zx/analysis/analyzer/expressions/traversal/enter.zx)：将多段顺序 `if` 改为单层 `match` 并前移只读标量提取；[calls/enter.zx](packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/enter.zx) 先前 `bad_cap0` 归零点从 `88 -> 0`。
    - 抽离 [expressions/traversal/dispatch.zx](packages/compiler/src/zx/analysis/analyzer/expressions/traversal/dispatch.zx) 并提前计算 `async_first` / `async_symbols` / `unary_expected` / `binary_expected`（避免 `{ ...work, expected: binaryHint({ state: work.state }) }` 在展开后继续观察 `work.state` 而污染整个 `enter.zx` 返回值，生成 `enter.zx` 的 `expressions.spans`/`symbols.span_start` `.cap = 0` 归零从 `20 -> 0`）。
    - [expressions/traversal/walk.zx](packages/compiler/src/zx/analysis/analyzer/expressions/traversal/walk.zx) 与 [statements/traversal/walk.zx](packages/compiler/src/zx/analysis/analyzer/statements/traversal/walk.zx)：改为直接 `current = match ...` 线性状态回写；[expressions/traversal/conditional.zx](packages/compiler/src/zx/analysis/analyzer/expressions/traversal/conditional.zx) 前移 `yes_type` / `result_type` 读取；[bindings/value.zx](packages/compiler/src/zx/analysis/analyzer/bindings/value.zx) 在 `capture(in)` 后复用 `captured.state`。
3. **Pilot 2d（`expressions/hints/` 改为纯 `Role.observe` 只读借用）**：
    - [expressions/hints/model.zx](packages/compiler/src/zx/analysis/analyzer/expressions/hints/model.zx)、[hints/enter.zx](packages/compiler/src/zx/analysis/analyzer/expressions/hints/enter.zx)、[hints/known.zx](packages/compiler/src/zx/analysis/analyzer/expressions/hints/known.zx)、[hints/field_fact.zx](packages/compiler/src/zx/analysis/analyzer/expressions/hints/field_fact.zx)：将只读 `context` / `facts` 从 `Work` 与 `loop` 可变状态结构体中移出，直接由调用参数借用传入，彻底消除 `dispatch.zx` 对 `sequence`/`object`/`call`/`template`/`matching` 与返回值的 6 处 `zx_weaken_88a486fe3dcea27a` 调用，使 `promote.zx` 中 `Local.expressions` 恢复按 2 倍几何扩容（试点期 `promote_alloc` 由 `61 MB / 87 MB scratch_cap` 降至 **`23 MB / 25 MB scratch_cap`**，降低 `3.5x`）。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |     Wave 176 基线 (`c08ef9ba0`) |          Wave 177 干净 `stage1` |          Wave 177 干净 `stage2`（新代码自生成效应） |            变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | ------------------------------: | ------------------------------: | --------------------------------------------------: | ---------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        | `8.05s` / `461 MB` / `11.20 MB` | `7.93s` / `450 MB` / `11.13 MB` |                 **`7.94s` / `356 MB` / `11.38 MB`** |    **`-105 MB` max_rss, `-0.11s`** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`) / `peak footprint`                          | `6.66s` / `28.72s` / `457.8 MB` |                               — |                 **`6.63s` / `28.72s` / `360.4 MB`** | **`-97.4 MB` footprint, `-0.03s`** |
| `03e_compile_done` `max_rss`                                                      |         `+441 MB`（第一高水位） |                               — |                                       **`+335 MB`** |        **`-106 MB`（不再是峰值）** |
| 全程 `max_rss`（`/usr/bin/time -l`）                                              |    `441.0 MB` (`462,438,400 B`) |                               — | **`351.6 MB`** (`368,721,920 B`，峰值转入 `07..09`) |          **`-89.4 MB` (`-20.3%`)** |

- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`collections.json`、`growth.json`、`host.json`、`execution.json`（`infer 4703ms, emit 3604ms, write 353ms`）、`main.json`（`infer 2943ms, emit 3025ms, write 310ms`）— **5/5 PASS**。
- **Tier 1 测试矩阵**：`packages/compiler` `zig build test`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）及 `packages/test` `test-slice-views`、`test-midend-opt`、`test-type-validation`、`test-standard-json`、`test-recursive-types`、`test-tagged-union`、`test-contracts` — 全部 PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +0 -0 NET=+0`、`MAX_SINGLE +0`、`SEED_NET=+0`、`EFF_RX_ZX +14 (eff +208/-194, raw +269/-264 net +5, new_files=1, unref=0, micro_wrap=0)`、`entries=+0`、`ptrCast=+0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦发现

随着 `03e_compile_done` 由 `+441 MB` 压回 `+335 MB`，当前全编译唯一新峰转为后端 `04..09`（`07_write_done` `max_rss = +351 MB`；`05c1_settle_done` `1150ms` / `note=53MB`、`06b_funcs_done` `662ms` / `cur_rss=+251MB`），以及前置 `02a_prefetch_done`（`+216 MB` / `note=107MB`）与 `ownership/ir/references.zx` 全表循环开销。下一步将继续按 `Phase B2` 压低 `04..09` 后端峰值并推进 `Phase C1+C2`。
