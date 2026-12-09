# Wave 210：端到端 `zray -> bin` 100x 瘦身与加速（`zxConvert` 泛型结构转换 + `ResolveContracts`/`ResolveStoreFields` 归位 `main`）

> 基线：`fdaee99c9` · 固定新 `stage0`：**`.zig-cache/verification-tmp/w210-stage2/bin/zxc-bootstrap`**（`11,896,848 B / 11.35 MB`，SHA-256 `59f5bac50ca0865d67ec6076e73b3f1245c0e73d1541374fd09d21979d0978d8`，Tier 2 空缓存三阶段按位不动点 & 四清单递归零差异 verified）· 零新增四类越界、零 `RawCode`、`packages/core/` 零改动、`entries.zig` `+0`、`unref=0`、`SEED_NET=+0`、零 `[PROBE]`/`worktree`/`--serve`/`zig` 残留。

## 1. 根因剖析与本波核心改动

1. **Track 1（`genz`）：消除 58 字段 `AstStorage` 等纯结构值内联 `.fromSlice(..., 0)` / `.view()` 代码膨胀**：
    - 全冷 `N=4` 基线（`fdaee99c9`）拆包发现：`main`（`21,299` `fromSlice` / `34,058` `view`）与 `execution`（`40,220` `fromSlice` / `60,056` `view`）存在大量在 `unrepresented`（含 `AstWriter` `NativeReference` 或本地构建大结构）调用者与 `Represented` `AstStorage` 子树之间逐字段展开 116 次 `.fromSlice(..., 0)`/`.view()` 的重复 AST 膨胀（单个文件 `scratch_backing.zx` 达 `1,154` 次 `fromSlice` / `231 KB` Zig，`emit_operation.zx` 达 `777` 次 / `158 KB`）。
    - 在 [packages/genz/src/analysis/growth/declarations/](../../../packages/genz/src/analysis/growth/declarations/build.rx) 通过纯结构化 `genz` AST 新增 [convert_fields.zx](../../../packages/genz/src/analysis/growth/declarations/convert_fields.zx)、[convert_value.zx](../../../packages/genz/src/analysis/growth/declarations/convert_value.zx)（含 [convert_value_preds.zx](../../../packages/genz/src/analysis/growth/declarations/convert_value_preds.zx) / [convert_value_exprs.zx](../../../packages/genz/src/analysis/growth/declarations/convert_value_exprs.zx)）与 [convert.zx](../../../packages/genz/src/analysis/growth/declarations/convert.zx)（`pub noinline fn zxConvert(comptime Dst: type, src: anytype) Dst`）；同步更新 [printer/declaration/function.zx](../../../packages/genz/src/printer/declaration/function.zx) 与 [type_shards/root_scope.zx](../../../packages/compiler/src/backends/zig/output/type_shards/root_scope.zx) 保持 `noinline` 与根作用域保留。
    - 在 [packages/genz/src/analysis/state/conversion/emit/build.rx](../../../packages/genz/src/analysis/state/conversion/emit/build.rx) 新增 [helper_eligible.zx](../../../packages/genz/src/analysis/state/conversion/emit/helper_eligible.zx) 与 [helper_call.zx](../../../packages/genz/src/analysis/state/conversion/emit/helper_call.zx)：对 `plan.kinds.length >= 6`、无 `Rows`/`TaggedUnion`、无 origin/unboxed/referenced 的纯结构值转换直接发射单次 `zxConvert` 调用（`w210-pilot-stage2` 实测：`main` `fromSlice` `-41%`、`execution` `fromSlice` `-49%`、共 `3,006` 处切换为 `zxConvert(`）。

2. **Track 2（`compiler/rx/analysis`）：将 `ResolveContracts` 与 `ResolveStoreFields` 从 `execution` 归位至 `main`（`rx_analysis_facade`）**：
    - 将本已依赖 `main` 已有 `parser` 与 `resolving` 闭包的 `ResolveContracts` / `ResolveStoreFields` 从 `rx/analysis/project/workflow`（`execution_rx_facade`）迁至 [rx/analysis/facade/dispatch_inference.rx](../../../packages/compiler/src/rx/analysis/facade/dispatch_inference.rx)（`generated_rx_analysis_facade`），拆出 [facade/model_types.zx](../../../packages/compiler/src/rx/analysis/facade/model_types.zx) 保持 `model.zx` 单文件 `< 240` 行，物理删除 `project/workflow/infer/{unwrap,wrap}_{contracts,store_fields}.zx` 4 个死包装文件，并更新 [constraints.zig](../../../packages/compiler/src/rx/analysis/project/constraints.zig) 与 [initializer.zig](../../../packages/compiler/src/rx/analysis/store/initializer.zig) 调用点（`execution` 生成函数文件数 `4,398 -> 4,279`，`-119`）。

## 2. 端到端冷/暖对比与 Tier 2 三阶段按位不动点验证

1. **端到端 `zray -> bin` 全冷 `N=4` `zxc-bootstrap`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`，空 `--cache-dir`）**：
    - **基线（`master@fdaee99c9`）**：`86.46s real`（`244.60s user`、`14.31s sys`） / **`1,150,386,176 B` (`1,097.1 MiB`) max RSS** / **`13,242,976 B` (`12.63 MB`) bin**。
    - **Track 1 Pilot（`w210-pilot-stage2`）**：`68.35s real`（`202.70s user`、`12.87s sys`） / **`1,030,914,048 B` (`983.2 MiB`) max RSS** / **`12,011,776 B` (`11.46 MB`) bin**。
    - **Wave 210 合入版（`w210-stage2`，`w210-stage1` 构建）**：**`67.86s real`**（`201.26s user`、`12.93s sys`） / **`1,029,193,728 B` (`981.5 MiB`) max RSS** / **`11,896,848 B` (`11.35 MB`) bin`**（较 `fdaee99c9` **`-18.60s` (`-21.5%`) / `-115.6 MiB`/`-1.28 MB`**；较 `13.00 MB`硬门禁留出`1.65 MB`余量，耗时与体积均优于 Wave 192`70.78s / 975.3 MiB / 11.86 MB`）。
    - **空缓存 `w210-stage3`（`w210-stage2` 自编译）**：`69.35s real`（`208.48s user`、`13.19s sys`） / **`1,015,185,408 B` (`968.2 MiB`) max RSS** / **`11,896,848 B` (`11.35 MB`) bin**。
    - **按位不动点**：`sha256(w210-stage2) == sha256(w210-stage3) == 59f5bac50ca0865d67ec6076e73b3f1245c0e73d1541374fd09d21979d0978d8`；`main`/`execution`/`io`/`host` 4 清单递归对比（忽略 `.zxc-inputs` 路径头）全部 **0 diffs**。

2. **3 轮 `smoke_stage1.py --bin w210-stage2`（默认红线 `<= 1200 MB / <= 12s / <= 13 MB`）**：
    - Run 1：`wall=5.99s max_rss=252MB bin=11.35MB STAGE1_SMOKE=PASS`
    - Run 2：`wall=6.02s max_rss=253MB bin=11.35MB STAGE1_SMOKE=PASS`
    - Run 3：`wall=5.99s max_rss=252MB bin=11.35MB STAGE1_SMOKE=PASS`

3. **用户程序端到端 `zxc build calc.zx --mode app --optimize small`（`packages/cli/zig-out/bin/zxc` ~`16 MB`）**：
    - **全冷（`--no-cache`，空 `ZXC_CACHE_DIR` + `ZIG_GLOBAL_CACHE_DIR`）**：**`4.16s real`**（`1.87s user / 1.67s sys`，较 `fdaee99c9` `4.93s` `-0.77s`） / **`327.1 MB` (`311.9 MiB`) max RSS** / **`167,304 B` bin**（较 `fdaee99c9` `184,584 B` `-17,280 B`），实测运行输出 `42`。
    - **缓存填充**：`0.72s real`（`fdaee99c9` `0.88s`） / `176.7 MB`（`168.5 MiB`） max RSS / `10.0 MB` footprint。
    - **热无改**：`0.00s real` / `12.9 MB`（`12.3 MiB`） max RSS / `5.85 MB` footprint（`fdaee99c9` `0.01s / 14.6 MB`）。

4. **全套单测与回归验证（`-Dstage0=w210-stage2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/compiler`：`zig build test` PASS；`packages/pkgs`：`zig build` PASS；`packages/cli`：`zig build` + `zig build test` PASS。
    - `scripts/verify_tier1.py`：`test-arena`（51.6s）与 `test-verification`（135.0s）PASS；全量 `packages/test` 16 套定向回归（`test-expression-bindings`、`test-tagged-union`、`test-cache-codec`、`test-semantic-cache`、`test-persistent-cache`、`test-rx-runtime`、`test-library-link`、`test-reduce-floating` 362 cases、`test-filter-traces`、`test-map-traces`、`test-toolchain` 8/8、`test-backend-publish`、`test-scanner-metadata`、`test-expression-preparation`、`test-template-preparation`、`test-type-parser`）+ `store_paths_test.ts`（16/16）+ `watch_test.ts`（1/1）全部 PASS。
    - （基线既有对照：已实测固定基线 `w204-stage2` 具有完全相同的 `test-rx-task-output`（32 pass / 4 fail / 18 leaks）与 `test-object-reduce`（24 compile errors）基线红灯，Wave 210 零新增回归；`test-zxc-build-modes` 默认调用 `packages/cli` `seed-stage0` 且不接收 `-Dstage0`。）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS`**（`PROD_ZIG: +9 -10 NET=-1`、`MAX_SINGLE=+1`、`SEED_NET=+0`、`EFF_RX_ZX=+825`、`unref=0`）。
