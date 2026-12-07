# Wave 176 收口记录（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · `Phase B2` Part 3 `AbiDefinitions` `state/tuple` COW 消除、`TypeTable` 单次扩展与分析 Arena 归还 OS）

> 基线：`0c8c37d26`（Wave 175 / `Phase B2` Part 2）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1 -> Pilot 2 -> Clean 收口）

1. **Pilot 2（消除 `genz` `AbiDefinitions` 中 `373 MB` `abi_scratch` 瞬时峰值：`state/tuple.zx` + `state/construct/aggregate.zx`）**：
    - 根因：`packages/genz/src/analysis/types/state/tuple.zx` 将只读输入中的 `values` / `views` 通过 `...in` 展开进循环并重新作为 `Output` 字段返回；编译器按值传输时经 `fromSlice(..., 0)` 抹除 `.cap = 0` 并导致调用方 `packages/genz/src/analysis/types/state/construct/aggregate.zx` 在每个 `Kind.Tuple` 上覆写 `optional.values` 与 `optional.views`（`.cap = 0`），使后续循环迭代在 `zxReserveExclusive` 中反复整表重分配拷贝 `~8,070+` 元素 `u32[]`（`align=4` 合计 `321 MB`、`ge32k = 256 MB / 6,216` 次）。
    - 修复：将 `state/tuple.zx` 改为直接返回 `Output = u32[]`（仅构造并追加可选 `in.origin` 的 `children` 列表），循环状态收窄为 `{ index, end, items }` 直接只读索引 `in.children` / `in.values` / `in.views`，移除对 `values`/`views` 的回写；`aggregate.zx` 同步接收 `const items = tuple(...)` 并移除 `values`/`views` 覆写。
    - 验证结果：新生成 `zxc_module_595e6820da3cb28f.zig` 中 `.cap = 0` 与 `zx_weaken_*` 彻底清零；`AbiDefinitions` `abi_scratch` 容量由 `373 MB` 降至 `19 MB`（`-354 MB` / `19.6x`），分配总量由 `335 MB` 降至 `22 MB`，`06a0_abi_defs_done` `cur_rss` 由 `+469 MB` 降至 `+181 MB`（`-288 MB`，耗时由 `32ms` 减半至 `16ms`），`04..09` 后端全过程 `max_rss` 压低至 `273 MB` 以内。
2. **Pilot 1a（`rx` 首新类型 `TypeTable` 双拷贝消除）**：
    - `packages/compiler/src/zx/analysis/expression.zig` 与 `packages/compiler/src/rx/analysis/flow_compile.zig`：当 `options.type_storage` 非空但尚为空表（`count() == 0`）时，直接在 `flow_compile` 中向 `self.type_storage` 写入首发新类型增量，`expression.zig` 的 `extended()` 同步按 `storage.count() != 0` 判定复用或一次快照提交，消除了 `.rx` 模块首次新增类型时的双重全表拷贝。
3. **Pilot 1b（`check.zig` / `commit.zig` 临时 Arena 改用 `page_allocator` 直接归还 OS）**：
    - `packages/compiler/src/zx/ownership/check.zig`（`analyzeWithSuffix`，出错消息再复制进 `allocator`）与 `packages/compiler/src/zx/analysis/semantic/merging/commit.zig`（`write`）将短生命周期临时 Arena 改为 `std.heap.page_allocator`，释放后立即向内核退页（相比多线程 `c_allocator` 杂志驻留，在 `03e_compile_done` 峰值实测降至 `432–441 MB`、`cur_rss = +198 MB`）。

## 2. 实测对比、测试与门禁结果

| 指标（`stage1` · 冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |                    Wave 175 基线 (`0c8c37d26`) |                                   Wave 176 (本波干净实测) |                     变化 |
| -------------------------------------------------------------------------------------------- | ---------------------------------------------: | --------------------------------------------------------: | -----------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                                   |                `8.02s` / `477 MB` / `11.20 MB` |                       **`8.05s` / `461 MB` / `11.20 MB`** |     **`-16 MB` max_rss** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`) / `peak memory footprint`                              |                         `6.70s` / `28.86s` / — |                       **`6.66s` / `28.72s` / `457.8 MB`** |  **`-0.04s` / `-0.14s`** |
| `06_types_done` (`cur_rss` / `dt`)                                                           |                         `475 MB` peak (`93ms`) |                                   **`+171 MB` (`+73ms`)** | **`-304 MB` 局部峰消除** |
| 全程 `max_rss`（`ZXC_PROFILE=1`）                                                            | `475 MB` (`498,679,808 B`，在 `06_types_done`) | **`441 MB`** (`462,438,400 B`，转移至 `03e_compile_done`) |             **`-34 MB`** |

- **5 清单冷编译（空 `out+cache`）**：`collections.json`、`growth.json`、`host.json`、`execution.json`（`infer 4784ms, emit 3590ms, write 365ms`）、`main.json`（`infer 2990ms, emit 3038ms, write 299ms`）— **5/5 PASS**。
- **Tier 1 测试矩阵**：`packages/compiler` `zig build test` 及 `packages/test` `test-slice-views`、`test-midend-opt`、`test-type-validation`、`test-standard-json`、`test-recursive-types`、`test-tagged-union`、`test-contracts` — 全部 PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +10 -14 NET=-4`、`MAX_SINGLE +2`、`SEED_NET=+0`、`EFF_RX_ZX -8 (unref=0)`、`entries=+0`、`ptrCast=+0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦发现（`03e_compile_done` 单文件 `zx_scratch` 炸弹）

随着 `06_types_done`（`373 MB -> 19 MB`）被彻底消除，全编译唯一高水位已暴露在 `03e_compile_done`（`272 MB -> 441 MB -> 198 MB`）：并行 `mixed/ahead.zig` 执行 `Zx.analyze` 时，单个 `.zx` 文件的 `host.analyze` `zx_scratch` 峰值达 `87 MB`（如 `genz/analysis/store/epoch/promote.zx` `87 MB`、`tarjan.zx`/`reader.zx`/`emit_fns.zx` `58 MB`、`emit_types.zx` `46 MB`、`bisimulate_object.zx`/`roots.zx`/`values.zx` `39 MB`），并发多核叠加贡献了 `+170..200 MB` 峰值。下一波将专攻 `host.analyze` 单模块 `zx_scratch` 与 `ownership/ir/references.zx` 开销，目标将冷态 `main.json` `max_rss` 压进 `<= 300 MB`。
