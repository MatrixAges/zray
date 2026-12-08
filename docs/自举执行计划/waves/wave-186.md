# Wave 186 收口记录（Tier 1 · 端到端 `zray -> bin` 基线/目标持久化与 `03e` 索引共享 / `Files.extra_arenas` 复用）

> 基线：`38a0fbe91`（Wave 185 / `Phase B2` Part 12）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 端到端 `zray -> bin` 100x 目标持久化与全冷实测基线

1. **目标约束持久化**：依用户要求，将「**100 倍优化目标在耗时与峰值 RSS 上均须以端到端 `zray -> bin` 全冷构建为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`，不仅限于 `zray -> .zig`）**」同步记入 [user_request.log](../../../docs/user_request.log)、[AGENTS.md](../../../AGENTS.md)、[todos_diagnosis.md](../../../docs/todos_diagnosis.md) 与 [perf_rss_100x_diagnosis.md](../../../docs/perf_rss_100x_diagnosis.md)（§1.0）。
2. **端到端 `zray -> bin` 全冷构建基线（Wave 186 首次实测，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - **编译器自举 `bin/zxc-bootstrap`（空 `--cache-dir` + `--summary all`）**：
        - `38a0fbe91` 基线：**`102.73s real`**（`199.13s user`, `12.62s sys`）、峰值 RSS **`3.58 GB`**（`3,848,830,976 B`）、`2,826,092` page reclaims；
        - 单体核心瓶颈：`compile exe zxc-bootstrap small native` 独占 **`~1m / MaxRSS: 3G`**（`execution` `4,077` 个生成函数未分区 + `main`/`execution` 469 共享模块重复 + `9.06 MB` 类型声明重复解析）；`partition-objects` `23s`、`execution` `11s`、`main` `9s`。
    - **10 行用户程序 `zxc build calc.zx --no-cache --optimize small --out app_bin`**：
        - **`7.71s real`**（`5.03s user`, `1.09s sys`）、峰值 RSS **`1.05 GB`**（`1,131,954,176 B`），`zray -> .zig` 仅占毫秒级，绝大部分墙钟与 1.05 GB 内存均由下游 `zig build-exe` + 运行时/标准库编译消耗。

## 2. 本波代码改动（`Phase B2` Part 13）

1. **Pilot 1（`03e_compile_done` 共享 `readonly_base_index`）**：
    - 在 [host/root.zig](../../../packages/compiler/src/zx/analysis/analyzer/host/root.zig)、[analyze.zig](../../../packages/compiler/src/zx/analysis/analyze.zig)、[mixed/zx.zig](../../../packages/compiler/src/rx/analysis/project/mixed/zx.zig) 与 [mixed/ahead.zig](../../../packages/compiler/src/rx/analysis/project/mixed/ahead.zig) 为纯只读公共分析体透传 `readonly_base_index: ?*const ConstructionIndex`，避免每模块全表重建；实测 `main.json` `03e_compile_done` 从 `1,372 ms` 降至 **`1,250–1,263 ms`（`-109 to -122 ms`）**，指令数 **`387.6B -> 368.1B`（`-19.5B / -5.0%`）**。
2. **Pilot 2（`Files.extra_arenas` 线程局部池复用）**：
    - 在 [generate_parser.zig](../../../packages/compiler/build/generate_parser.zig) 限制 `files.extra_arenas` 仅按 `worker_count`（`<= 12`）分配一次并按索引持续复用，替代跨批反复创建 `page_allocator` Arena。

## 3. 实测对比、测试与门禁结果

| 指标（冷构建 · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`） |                                      Wave 185 (`38a0fbe91`) |                                              Wave 186 干净 `stage2` |                                                           变化（`stage2` vs 基线） |
| :------------------------------------------------------------------ | ----------------------------------------------------------: | ------------------------------------------------------------------: | ---------------------------------------------------------------------------------: |
| 端到端全冷 `bin/zxc-bootstrap`（空 `--cache-dir`）                  | `102.73s real` / `199.13s user` / `3.58 GB` / `2,826k` 缺页 | `105.93s real` / **`189.27s user`** / `3.64 GB` / **`2,097k`** 缺页 | **`user -9.86s`** / **`-729k` 缺页**（`execution` `11s -> 9s`、`main` `9s -> 7s`） |
| `smoke_stage1.py`（`main.json`，墙钟 / `max_rss` / `bin`）          |                                 `6.63s / 229 MB / 11.38 MB` |                                     **`6.56s / 236 MB / 11.38 MB`** |                                           **`-0.07s` wall**（`STAGE1_SMOKE=PASS`） |
| 冷 `ZXC_PROFILE=1` `main.json`（空 `out+cache`）                    |                                                     `5.35s` |                       **`5.18s`** / `5.24s`（`225.6` / `233.9 MB`） |                           **`-0.17s`**（`infer 2026ms, emit 2596ms, write 267ms`） |
| 冷 `execution.json`（空 `out+cache`）                               |                                        `6.99s` / `488.1 MB` |                                            **`6.81s` / `487.5 MB`** |                                                                       **`-0.18s`** |

- **逐字节等价校验**：干净 `stage2` 在空 `out+cache` 下的 `main.json` 全量输出与 `38a0fbe91` 基线比对（排除 `.zxc-inputs`）零差异（`DIFF_CLEAN=0`）。
- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`main`（`5.18s / 225.6 MB`）、`execution`（`6.81s / 487.5 MB`）、`host`（`0.28s`）、`collections`（`0.14s`）、`growth`（`0.21s`）— **5/5 `ALL_5_MANIFESTS=PASS`**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — PASS。
    - `packages/cli` `zig build test` — PASS。
    - `packages/test` Batch A（`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-module-graphs` at `-j2`）与 Batch B（`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts` at `-j2`）— `PACKAGES_TEST_BATCHES=PASS`。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +11 -16 NET=-5`、`EFF_RX_ZX +0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 4. 下一波聚焦方向（主攻端到端 `.zig -> bin` 峰值 RSS 与总耗时）

1. **用户程序 `zxc build` 端到端冷耗时与 RSS 拆解（`7.71s / 1.05 GB` -> 目标量级压缩）**：精确剖析 10 行程序传给 `zig build-exe` 的文件清单、体积与编译参数，切除无关运行库/标准库源码编译与冗余 `-Osmall` LLVM 开销。
2. **拆解编译器自举 `compile exe zxc-bootstrap` `3.0 GB / ~60s` 单体瓶颈**：在 [build.zig](../../../packages/compiler/build.zig) 与 [parser.zig](../../../packages/compiler/build/parser.zig) 将未分区的 `execution`（`4,077` 函数）分区缓存出单体、消除 `main`/`execution` 469 共享模块重复，并压缩重复解析 5+ 次的 `types.zig`/`types/`（`9.06 MB`）。
