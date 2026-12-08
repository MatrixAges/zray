# Wave 182 收口记录（Tier 1 · 纯 `100x` 冷态耗时与 RSS 波 · `Phase B2` Part 9 `05c` 死表 `usage.plan` 清除、`sites/classify` 快路径与工作池收紧）

> 基线：`00557208f`（Wave 181 / `Phase B2` Part 8）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1 + Pilot 2 全数通过）

1. **Pilot 1（清除 `05c` `usage.plan` 14 组死表保留、删除死路径 `sites/query.zx` 与消除 `Query` 复制）**：
    - 实证确认 [levels/usage.zx](packages/genz/src/analysis/uniqueness/function/levels/usage.zx) 中的 `index >= first[root + 1]` 回退分支永远不可达（`slot_first` 已完整预建全部 `[0..symbols+expressions]` 区间）。将该分支连同 [sites/query.zx](packages/genz/src/analysis/uniqueness/sites/query.zx) 一并移除，将 [sites/model.zx](packages/genz/src/analysis/uniqueness/sites/model.zx) `Facts` 精简为 `{ slot_first, states }`，同步更新 [sites/build.rx](packages/genz/src/analysis/uniqueness/sites/build.rx)、[function/prepare/retain.zx](packages/genz/src/analysis/uniqueness/function/prepare/retain.zx) 及 9 处 `usage.slot_first` 读取点。
    - 彻底避免每函数 `retain.zx` 向 `worker.lasting` 深拷贝与保留 14 条 `usage.plan.{first, sites.*}` 数组：`05c1_settle_done` `note` 从 `54 MB` 降至 **`30 MB`**（`-24 MB`），`05c3` `cur_rss` 由 `+217 MB` 降至 `+193 MB`。
    - 将 `slot: u32` 直接作为独立标量字段传入 [sites/role.zx](packages/genz/src/analysis/uniqueness/sites/role.zx)，消除 [sites/consumes.zx](packages/genz/src/analysis/uniqueness/sites/consumes.zx) 热循环中每次 `{ ...in.query, slot }` 约 1 KB 结构复制并精简 `Query` 中 3 个冗余字段。
2. **Pilot 2（`sites/classify.zx` 单点/全观察/一致位快路径与 `05c` 工作池上限收紧）**：
    - 在 [sites/classify.zx](packages/genz/src/analysis/uniqueness/sites/classify.zx) 新增内聚复用模块 [sites/classify/push_repeated.zx](packages/genz/src/analysis/uniqueness/sites/classify/push_repeated.zx)，针对 `first == end`、单站点（`first + 1 == end`，跳过 `contested` 嵌套扫描，非 `Role.argument` 免调 `consumes`）、多站点全观察 `all_observe` 及全覆盖非参数一致站点 `uniform`（仅调 1 次 `slotUsage`）走零扫描快路径。
    - 将 [ahead.zig](packages/genz/src/zx/uniqueness/ahead.zig) `Ring.max_threads` 由 `10` 调高至 `12`，同时收紧 `worker.scratch`（`512 -> 128 << 10`）、[bodies.zig](packages/genz/src/zx/uniqueness/program/bodies.zig) `prepare_scratch`（`512 -> 128 << 10`）、[visits.zig](packages/genz/src/zx/uniqueness/program/visits.zig) `worker.kept`（`256 -> 64 << 10`）与 [driver.zig](packages/genz/src/zx/uniqueness/program/driver.zig) `step_arenas`/`batch_arenas`（`512/256 -> 128/64 << 10`）。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |   Wave 181 基线 (`00557208f`) |            Wave 182 干净 `stage2` |                            变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | ----------------------------: | --------------------------------: | -------------------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        |   `8.15s / 227 MB / 11.38 MB` |   **`7.66s / 230 MB / 11.38 MB`** |                    **`-0.49s` wall (`227–230MB`)** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`)                                             |              `6.77s / 29.03s` |              **`6.55s / 27.66s`** | **`-0.22s` wall / `-1.37s` user (`-23.74B` 指令)** |
| 全程 `/usr/bin/time -l` `max_rss`                                                 | `239.56 MB` (`251,199,488 B`) | **`231.14 MB` (`242,368,512 B`)** |                                     **`-8.42 MB`** |
| `peak memory footprint`                                                           | `231.13 MB` (`242,354,048 B`) | **`223.36 MB` (`234,211,128 B`)** |                                     **`-7.77 MB`** |
| `05c1_settle_done` 首轮 `dt` / `note`                                             |             `1,162 ms / 54MB` |               **`927 ms / 30MB`** |      **`-235 ms` (`-20.2%`) / `-24 MB` `lasting`** |
| `05c` 唯一性全段耗时 / `max_rss`                                                  |          `1,853 ms / +225 MB` |          **`1,558 ms / +220 MB`** |                 **`-295 ms` (`-15.9%`) / `-5 MB`** |
| `06b_funcs_done` `max_rss`                                                        |                     `+239 MB` |                     **`+231 MB`** |                                        **`-8 MB`** |

- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`collections`、`growth`、`host`、`execution`（`emit 3,863 -> 3,477 ms` **-386 ms**）、`main` — **5/5 PASS**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — `COMPILER_TEST=PASS`。
    - `packages/cli` `zig build test` — `CLI_TEST=PASS`。
    - `packages/test` Batch A (`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`) 与 Batch B (`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts`) — `TEST_BATCH_A=PASS`、`TEST_BATCH_B=PASS`。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +9 -9 NET=+0`、`EFF_RX_ZX +64`、`unref=0`、`micro_wrap=0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦方向（继续 `100x` 冷态耗时与 RSS 攻关）

1. **后端 `05c` 与 `06b_funcs` 余留热点（继续压降冷墙钟与 RSS 至 `<= 200 MB` / `<= 3–4s`）**：
    - 剖析 `05c1_settle_done` 剩余 `927 ms` 中每体分析与图/摘要合并成本，以及 `06b_funcs_done`（`704 ms`，`max_rss +231 MB`）中的并发峰值与函数级发射耗时。
2. **构图去重与前端预取/编译（`02a_prefetch_done` `note=97MB` + `03e` `1,739 ms` + `03d` `740 ms`）**：
    - 核查 `shared_generation.zig` 与 `project.zig` 两次 `source_graph.build` 及 `execution` vs `main` 共享模块重复分析，推进前端 `03d`/`03e` 与 `02a` 降耗降峰。
