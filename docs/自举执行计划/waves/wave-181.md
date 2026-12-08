# Wave 181 收口记录（Tier 1 · 纯 `100x` 冷态 RSS 波 · `Phase B2` Part 8 末段 `07_write_done` 打印帧风暴与 `06b_funcs_done` 并发峰值消解）

> 基线：`99a01e82b`（Wave 180 / `Phase B2` Part 7）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1–4 全数通过）

1. **Pilot 1（`output/type_shards` 组件与作用域分析扁平化）**：
    - 扁平化 [components.zx](packages/compiler/src/backends/zig/output/type_shards/components.zx) 及 [scope/{closure,mark,read_files,scan}.zx](packages/compiler/src/backends/zig/output/type_shards/scope/closure.zx)、[scope/next.rx](packages/compiler/src/backends/zig/output/type_shards/scope/next.rx) 中的嵌套循环与 COW 切片传递。
2. **Pilot 2（`aliases` 与 `partition/root` 原地 AST 追加）**：
    - 在 [aliases.zx](packages/compiler/src/backends/zig/output/type_shards/render/aliases.zx) 与 [partition/root/{indexed_modules,modules}.zx](packages/genz/src/analysis/partition/root/modules.zx) 中改为原地 AST 列追加，物理删除 `alias_value.zx` 与 `item.zx` 两个小分配助推器。
3. **Pilot 3（`genz/printer` 零堆分配快路径 + 批渲染防 `concat` — 彻底压平 `07_write_done` `124 MB` `tree_scratch` 尖峰）**：
    - 在 [chunks.zx](packages/genz/src/printer/chunks.zx) 与内聚辅助模块 [chunks/{empty_frame,emit_name,expand,push_binding,push_expr}.zx](packages/genz/src/printer/chunks/push_expr.zx) 中为热路径（`Constant`/`Variable` 声明与 `String`/`Identifier`/`Integer`/`Field`/`Binary`/`Builtin`/`Call` 及基础字面量表达式）建立零临时 `Frame[]` 分配直出/压栈快路径。
    - 同步将 [type_shards/const.zx](packages/compiler/src/backends/zig/output/type_shards/const.zx) `alias_batch_size` 与 [render/file.rx](packages/compiler/src/backends/zig/output/type_shards/render/file.rx) 批阈值从 `64` 提升至 `512`，并在 [render/batch/record.zx](packages/compiler/src/backends/zig/output/type_shards/render/batch/record.zx) 单块时改为 `push` 以消除批切片重复拷贝。
    - 效果：`07_write_done` 不再抬升全局峰值（`dt` 从 `315 ms` 降至 **`271 ms`**，`cur_rss` 稳于 `+160 MB`，整体冷态 `max_rss` 从 `277.83 MB` 降至 `248.61 MB`）。
4. **Pilot 4（`06b_funcs_done` 工作线程与批次并发峰值收紧）**：
    - 将 [modules.zig](packages/compiler/src/backends/zig/modules.zig) 每线程 `arena.reset` 上限由 `512 << 10` 调低至 `128 << 10`、生成提交批次 `batch_size` 由 `512` 调低至 `128`（实测较 `256` 稳定再省 ~8–12 MB，冷墙钟仅波动 `+0.02s`），并将 [types.zig](packages/genz/src/zx/types.zig) `TypeScratch.expr_scratch.reset` 由 `256 << 10` 调低至 `64 << 10`：`06b_funcs_done` 峰值由 `+247 MB` 降至 **`+239 MB`**，`smoke_stage1.py` 降至 **`227 MB`**。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |   Wave 180 基线 (`99a01e82b`) |            Wave 181 干净 `stage2` |                           变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | ----------------------------: | --------------------------------: | ------------------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        |   `7.85s / 278 MB / 11.36 MB` |   **`8.15s / 227 MB / 11.38 MB`** |                   **`-51 MB max_rss` (`-18.3%`)** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`)                                             |              `6.72s / 29.12s` |                  `6.77s / 29.03s` |             `428.12B` 指令（`-0.62B` / 基本持平） |
| 全程 `/usr/bin/time -l` `max_rss`                                                 | `277.83 MB` (`291,323,904 B`) | **`239.56 MB` (`251,199,488 B`)** |                        **`-38.27 MB` (`-13.8%`)** |
| `peak memory footprint`                                                           | `269.77 MB` (`282,871,752 B`) | **`231.13 MB` (`242,354,048 B`)** |                        **`-38.64 MB` (`-14.3%`)** |
| `06b_funcs_done` `max_rss`                                                        |                     `+247 MB` |                     **`+239 MB`** |                                       **`-8 MB`** |
| `07_write_done` `dt` / `cur_rss` / `max_rss`                                      |     `315ms / +161MB / +277MB` |     **`271ms / +160MB / +239MB`** | **`-44ms` / `-38 MB` 尖峰归零（不再高于 `06b`）** |

- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`collections`、`growth`、`host`、`execution`、`main` — **5/5 PASS**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — `COMPILER_TEST=PASS`。
    - `packages/cli` `zig build test` — `CLI_TEST=PASS`。
    - `packages/test` Batch A (`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`) 与 Batch B (`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts`) — `TEST_BATCH_A=PASS`、`TEST_BATCH_B=PASS`。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +8 -8 NET=+0`、`EFF_RX_ZX +299`、`unref=0`、`micro_wrap=0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦方向（继续 `100x` 冷态耗时与 RSS 攻关）

1. **后端唯一性与前端热路径冷墙钟突破（`6.77s -> <= 3–4s`）**：
    - 剖析 `05c` 唯一性全段（当前 `1,853 ms`，首轮 `05c1_settle_done` `1,162 ms`、`05c3` `cur +217 MB / max +225 MB`）、`03e_compile_done`（`1,701 ms`）与 `03d_solver_done`（`746 ms`）。
2. **构图与预取常驻内存去重（`239 MB -> <= 150 MB`）**：
    - 核查 `02a_prefetch_done`（`note=97MB`，`+110 MB` 增量）与 `shared_generation.zig` / `project.zig` 两次 `source_graph.build` 及 `execution` vs `main` 共享模块重复分析。
