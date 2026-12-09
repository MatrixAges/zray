# Wave 213：跨清单重复函数与 Facade 消除（`Cache` 6 操作并入 `compiler_facade` + `execution_frontend_facade` 迁回 `main`）

> 基线：`deb4100a9` · 新晋固定 `stage0`：**`.zig-cache/verification-tmp/w213-stage2/bin/zxc-bootstrap`**（`11.02 MB` / `11,552,080 B`，SHA-256 `79680bfcc3003e2909bfb92dc3574fa9a7e0bf507a76fca64c3e6408af63641d`）· `PROD_ZIG: +7 -8 NET=-1`、`SEED_NET=+0`、`EFF_RX_ZX=+37`（`unref=0`、`micro_wrap=0`）、零新增四类越界、`packages/core/` 零改动、零 `[PROBE]`/`worktree`/`--serve`/`zig` 残留。

## 1. 试点定位与架构取舍

1. **Pilot 1（已干净回退，严守 `> 1.5x` RSS 熔断）**：
    - 尝试将整条 `execution_compiler_facade` 从 `entries.execution` 整体迁入 `entries.main`。虽然二进制缩至 `10.88 MB`（`__TEXT 11,690,150 -> 11,208,649 B`，`-481,501 B`），但 `smoke_stage1.py` 峰值 RSS 暴涨 **`252 -> 486 MB`**（`1.93x > 1.5x` 硬红线，墙钟 `7.80s–9.93s`）。
    - 根因：`execution_compiler_facade` 的 `Hardware` / `VerifySymbolicProgram` 分组拖入 `151` 个重型模块（`expr.zx`、`block.zx`、`compute.rx` 等），仅共享 `29` 个模块，引发 `03e_compile_done` 瞬态尖峰。当即回退 Pilot 1 全部改动并重设计。

2. **Pilot A（保留：将 `execution_compiler_facade` 中 6 个高重合 `Cache` 操作迁入 `compiler_facade`）**：
    - `RunGenerationCacheWriter`、`StoreGenerationCacheRecord`、`ApplicationInitializerWorkflow`、`LibraryInitializerWorkflow`、`InputSnapshotAccept`、`InputSnapshotSeal` 零依赖 execution 专属 host，直接接入 [packages/compiler/src/backends/facade/](../../../packages/compiler/src/backends/facade/facade.rx)（新增 [operation.zx](../../../packages/compiler/src/backends/facade/operation.zx) 保持 [model.zx](../../../packages/compiler/src/backends/facade/model.zx) 在 240 行 Lint 上限内，并更新 [request.zx](../../../packages/compiler/src/backends/facade/request.zx)、[group.zx](../../../packages/compiler/src/backends/facade/group.zx)、[dispatch_cache.rx](../../../packages/compiler/src/backends/facade/dispatch_cache.rx)、[dispatch_library.rx](../../../packages/compiler/src/backends/facade/dispatch_library.rx)、[dispatch_inputs.rx](../../../packages/compiler/src/backends/facade/dispatch_inputs.rx)）。
    - 删除 `packages/compiler/src/backends/execution_facade/` 下冗余 `Cache` 分组及 14 个文件（含 `dispatch_cache.rx` 与 13 个 `tagged/*.zx` 包装），同步更新 [backends/zig/cache.zig](../../../packages/compiler/src/backends/zig/cache.zig)、[backends/zig/library.zig](../../../packages/compiler/src/backends/zig/library.zig) 与 [backends/facade/scratch.zig](../../../packages/compiler/src/backends/facade/scratch.zig)（移除无用 `execution` 常量）。
    - **Pilot A 实测**（`w213-pilotA-stage1`）：`11.11 MB`（`__TEXT 11,439,017 B`，较 `w210-stage2` **`-251,133 B`**），`smoke_stage1.py` 零 RSS 尖峰：**`253 MB` RSS / `5.92s` wall**（首次 AMFI 扫描 `7.06s`），`execution` 函数文件降至 `4,060`。

3. **Pilot B（保留：将 `execution_frontend_facade` 迁回 `entries.main`）**：
    - `zx/modules/execution_facade/facade.rx` 同样零依赖 execution 专属 host（`project_host`/`lowering_host`/`output_host`/`hardware_graph_host`/`ast_rows`），且在 [entries.zig](../../../packages/compiler/build/entries.zig) 中迁移后净增行 `+0`。
    - **Pilot B 实测**（`w213-pilotB-stage1`）：`11.00 MB`（`__TEXT 11,326,137 B`，较 `w210-stage2` **`-364,013 B`**），`smoke_stage1.py` **`266–267 MB` RSS / `6.25s` wall**（`6.63s` 首启），`main` `3,829` 函数文件，`execution` 进一步降至 **`3,833` 函数文件**（较 Wave 212 `4,977` 净削 **`-1,144`** 函数文件）。

## 2. 端到端冷/暖对比与 Tier 2 按位不动点验证

1. **Tier 2 空 `--cache-dir` 全冷 `N=4` `zxc-bootstrap`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）与按位不动点**：
    - `w213-stage2`（`w213-pilotB-stage1` 编译）：**`68.68s real`**（`202.39s user / 12.78s sys`） / **`950,353,920 B`（`906.3 MiB`）** max RSS（较 `w210-stage2` `981.5 MiB` **`-75.2 MiB`**，较 `w212-stage3` `992.2 MiB` **`-85.9 MiB`**） / **`11,552,080 B`（`11.02 MB`）** bin（`__TEXT = 11,348,529 B`，较 `w210-stage2` **`-341,621 B`**；`__DATA = 709,072 B`）。
    - `w213-stage3`（`w213-stage2` 编译）：**`68.77s real`**（`202.62s user / 12.85s sys`） / **`941,981,696 B`（`898.3 MiB`）** max RSS（较 `w210-stage2` **`-83.2 MiB`**） / `11.02 MB` bin。
    - **按位不动点**：`sha256(w213-stage2) == sha256(w213-stage3) == 79680bfcc3003e2909bfb92dc3574fa9a7e0bf507a76fca64c3e6408af63641d`；四清单生成代码（`main` 4,703 生成文件 / `execution` 4,462 / `io` 279 / `host` 291，共 **`9,735` 个生成文件**，较 Wave 212 `10,048` 减少 **`-313` 文件**）逐字节 **`0 diffs`**。因全面通过按位不动点与回归矩阵，且二进制体积（`-344,768 B`）及全冷自举 RSS（`-75.2 to -83.2 MiB`）显著优于 `w210-stage2`，已将 **`w213-stage2`** 晋升为 `.zig-cache/.cleanup-keep` 第 1 行默认 `stage0`。

2. **3 轮 `smoke_stage1.py --bin w213-stage2`（默认红线 `<= 1200 MB / <= 12s / <= 13 MB`）**：
    - Run 1：`wall=6.24s max_rss=266MB bin=11.02MB STAGE1_SMOKE=PASS`（`infer 2134ms, emit 3274ms, write 267ms`）
    - Run 2：`wall=6.22s max_rss=267MB bin=11.02MB STAGE1_SMOKE=PASS`（`infer 2146ms, emit 3289ms, write 214ms`）
    - Run 3：`wall=6.27s max_rss=266MB bin=11.02MB STAGE1_SMOKE=PASS`（`infer 2152ms, emit 3282ms, write 277ms`）

3. **用户程序端到端 `zxc build calc.zx --mode app --optimize small`（`packages/cli/zig-out/bin/zxc`）**：
    - **全冷（`--no-cache`，空 `ZXC_CACHE_DIR` + `ZIG_GLOBAL_CACHE_DIR`）**：`4.30s real`（`1.88s user / 1.67s sys`） / **`327,106,560 B` (`311.95 MiB`)** max RSS（`77,464,032 B` footprint） / `167,312 B` bin，输入 `40` 输出 `42`。
    - **缓存填充（`--out calc-fill.bin`）**：`3.97s real`（`1.23s user / 1.63s sys`） / `255,049,728 B`（`243.23 MiB`） max RSS（`81,248,904 B` footprint）。
    - **暖缓存换输出路径重编（`--out calc-warm.bin`，命中 `ZXC_CACHE_DIR` + `ZIG_GLOBAL_CACHE_DIR`）**：`0.69s real`（`0.64s user / 0.12s sys`） / `176,930,816 B`（`168.73 MiB`） max RSS（`5,833,112 B` footprint）。

4. **全套单测与合规门禁（`-Dstage0=w213-stage2 -Dgenerated-partitions=4`）**：
    - `packages/compiler`：`zig build test` PASS；`packages/pkgs`：`zig build` PASS；`packages/cli`：`zig build` + `zig build test` PASS。
    - `packages/test`：`test-arena`（`ReleaseSafe`）、`test-verification`、`test-expression-bindings`、`test-tagged-union`、`test-cache-codec`、`test-semantic-cache`、`test-persistent-cache`、`test-rx-runtime`、`test-library-link`、`test-reduce-floating`、`test-filter-traces`、`test-map-traces`、`test-loop-string-copy`、`test-ownership-contracts`、`test-midend-opt`、`test-module-generation`、`test-map-set`、`test-rx-store-paths`、`test-rx-watch` 全部 PASS（`PACKAGES_TEST_MATRIX_OK`）。
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG: +7 -8 NET=-1`、`SEED_NET=+0`、`EFF_RX_ZX=+37`、`unref=0`、`micro_wrap=0`、`DELETED_RX(1)`）。
