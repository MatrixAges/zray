# Wave 212：端到端 `zray -> bin` 100x 代码瘦身与类型分片 `@import` 去重（`filter_trivial` 消解平凡操作数提升 + `type_shards` `@import` 去重）

> 基线：`c5987121d` · 固定 `stage0` 仍保持 **`.zig-cache/verification-tmp/w210-stage2/bin/zxc-bootstrap`**（`11.35 MB`，SHA-256 `59f5bac5...`）· 零新增四类越界、零 `RawCode`、`packages/core/` 零改动、`entries.zig` `+0`、`unref=0`、`SEED_NET=+0`、`PROD_ZIG +0/-0`、零 `[PROBE]`/`worktree`/`--serve`/`zig` 残留。

## 1. 根因剖析与本波核心改动

1. **Track 1（`genz`：消除非扩展/非 `thread_return` 对象字面量中纯平凡操作数 `const operand_N` 提升）**：
    - 基线生成产物中 `main` + `execution` 合计包含 `341,461` 条 `const operand_N = ...;` 绑定，其中大多数为纯无副作用原子常量或直接字段读取。
    - 新增 [packages/genz/src/analysis/aggregate/operands/filter_trivial.zx](../../../packages/genz/src/analysis/aggregate/operands/filter_trivial.zx)，并在 [tasks/parallel/execute/object_source.zx](../../../packages/genz/src/analysis/tasks/parallel/execute/object_source.zx) 与 [value/call/argument/materialize/object_source.zx](../../../packages/genz/src/analysis/value/call/argument/materialize/object_source.zx) 接入：
        - **关键不变量保护**：（a）`thread_return == true` 保留原始 `evaluation` 避免就地更新读写冲突；（b）通过 `field_values` 成员检查严格保留 `{ ...base, ... }` 对象扩展基表达式的预绑定——Pilot 1 曾未做 `field_values` 过滤而误删扩展基（如 `state.table`），导致 34 处扩展字段回退为 `fromSlice(..., 0)` + `.view()`（`execution` 新增 `+3,062 fromSlice`、`__TEXT +604 KB`）；Pilot 2 加入 `field_values` 约束后彻底清零回归（`main -13`、`execution` `3,683` 个唯一模块净减 `-4,006.3 KB`）。
    - 结果：`main` + `execution` 累计消除 `-59,342` 条 `const operand_N`（`main` `150,335 -> 128,455`，`execution` `191,126 -> 153,664`）及对应单层 `block_N` 包装。

2. **Track 2（`compiler/backends/zig/output/type_shards`：类型分片重复 `@import` 局部绑定去重）**：
    - 基线 `types/abi_*.zig` 与 `types.zig` / `part_*_abi.zig` 中共重复展开约 `95,000` 次内联 `((@import("../types_ref/b_XX.zig")).shard).value_X` 与 `(@import("types/abi_XX_...")).value_X`。
    - 新增 [packages/compiler/src/backends/zig/output/type_shards/render/dedup_imports.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/dedup_imports.zx) 并更新 [aliases.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/aliases.zx) 与 [file.rx](../../../packages/compiler/src/backends/zig/output/type_shards/render/file.rx)：对同文件内引用 `>= 2` 次的 `(path, via)` 按确定性出现顺序提升为文件顶部私有 `const zxc_shard_<hex> = (@import(path)).shard;`（或 `@import(path)`），后续条目改为 `pub/const value_X = (zxc_shard_<hex>).value_X;`。
    - 结果：四清单 `types/` + `*_abi.zig` 的 `@import(` 次数由约 **`95,000` 骤降至 `11,476`**（`main` `4,352`、`execution` `4,377`、`io` `1,511`、`host` `1,236`，降幅 **`~90%`**）。

## 2. 端到端冷/暖对比与 Tier 2 按位不动点验证

1. **生成 `.zig` 产物规模对比（`w212-cold-cache-2` vs `c5987121d` 基线）**：
    - `main`：`45.85 MB`（`1,022,398` 行）→ **`42.03 MB`**（`954,216` 行，**`-3.82 MB`**）
    - `execution`：`53.76 MB`（`1,143,335` 行）→ **`48.50 MB`**（`1,053,353` 行，**`-5.26 MB`**）
    - 两主力清单合计 **`99.61 MB -> 90.53 MB`（`-9.08 MB` / `-158,164` 行）**；`io` `1.09 MB`、`host` `1.65 MB`。

2. **Tier 2 空 `--cache-dir` 全冷 `N=4` `zxc-bootstrap`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）与按位不动点**：
    - `w212-stage2`（`w212-stage1` 编译）：`70.85s real`（`209.63s user / 12.98s sys`） / **`1,037,320,192 B` (`989.3 MiB`)** max RSS / `11.39 MB` bin（`__TEXT = 11,736,753 B`，`__DATA = 709,968 B`）。
    - `w212-stage3`（`w212-stage2` 编译）：`70.97s real`（`209.37s user / 12.94s sys`） / **`1,040,449,536 B` (`992.2 MiB`)** max RSS / `11.39 MB` bin。
    - **按位不动点**：`sha256(w212-stage2) == sha256(w212-stage3) == 5b10ca04217e3c699b84dedb1d0da05fad7c2b22ff807adef3e3022542bd3276`；`main`（4,501 文件）、`execution`（4,977 文件）、`io`（279 文件）、`host`（291 文件）全部 **10,048 文件 0 diffs**。

3. **关键架构实证结论（为什么不替换固定 `stage0` 并指导下一波 100x 方向）**：
    - 尽管生成 `.zig` 文本缩减了 `-9.08 MB`、类型 `@import` 砍掉 `~90%`，但 `w212-stage2` 二进制体积较 `w210-stage2`（`11.35 MB`）略增 `+46.5 KB`（新辅助逻辑 `__TEXT`），全冷 `N=4` 编译耗时（`70.9s` / `209.4s user` vs `w210-stage3` `69.35s` / `208.5s user`，`+0.4%` CPU 波动）与峰值 RSS（`989–992 MiB`）并未因纯 Zig 语法层折叠而出现数量级下降——证实 Zig 前端本已在 AstGen/Sema 中复用单文件 `@import` 并折叠局部只读 `const operand_N`。因此本波保留 **`.zig-cache/verification-tmp/w210-stage2/bin/zxc-bootstrap`** 为固定 `stage0`，后续 100x 端到端冷 `zray -> bin` 优化须直击 **LLVM IR 与 `__TEXT` 真实指令减量**（如扩大 `zxConvert` 覆盖消除剩余 `33,200+ fromSlice`、消除 `main`/`execution` 间 `1,075` 份重复编译的 `zxc_module_*`、或压缩全局类型/导出扇出）。

4. **3 轮 `smoke_stage1.py --bin w212-stage2`（默认红线 `<= 1200 MB / <= 12s / <= 13 MB`）**：
    - Run 1：`wall=7.02s`（新二进制首启 AMFI 扫描） `max_rss=252MB bin=11.39MB STAGE1_SMOKE=PASS`
    - Run 2：`wall=5.95s max_rss=252MB bin=11.39MB STAGE1_SMOKE=PASS`（`infer 1978ms, emit 3167ms, write 246ms`）
    - Run 3：`wall=5.92s max_rss=252MB bin=11.39MB STAGE1_SMOKE=PASS`（`infer 1932ms, emit 3149ms, write 278ms`）

5. **用户程序端到端 `zxc build calc.zx --out calc.bin --mode app --optimize small`（`packages/cli/zig-out/bin/zxc`）**：
    - **全冷（`--no-cache`，空 `ZXC_CACHE_DIR` + `ZIG_GLOBAL_CACHE_DIR`）**：`4.21s real`（`1.80s user / 1.69s sys`） / **`310.5 MiB` (`325.6 MB`)** max RSS / **`166,248 B` bin**（较 `w210` `167,304 B` 再降 **`-1,056 B`**），运行输出 `42`。
    - **缓存填充**：**`0.60s real` / `163.1 MiB` (`171.0 MB`)** max RSS / `8.29 MB` footprint（优于 `w210` `0.72s / 168.5 MiB / 10.0 MB`）。
    - **热无改**：**`0.00s real` / `10.4 MiB` (`10.9 MB`)** max RSS / `3.85 MB` footprint（优于 `w210` `12.3 MiB / 5.85 MB`）。

6. **全套单测与门禁（`-Dstage0=w212-stage2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/compiler`：`zig build test` PASS；`packages/pkgs`：`zig build` PASS；`packages/cli`：`zig build` + `zig build test` PASS。
    - `packages/test`：`test-arena`（`ReleaseSafe`）、`test-verification`（31 CLI + all Node tests）、`test-expression-bindings`、`test-tagged-union`、`test-cache-codec`、`test-semantic-cache`、`test-persistent-cache`、`test-rx-runtime`、`test-library-link`、`test-reduce-floating`（362/362）、`test-filter-traces`、`test-map-traces`、`test-loop-string-copy`、`test-ownership-contracts`、`test-midend-opt`、`test-module-generation`、`test-map-set` 全部 PASS；`store_paths_test.ts`（16/16）与 `watch_test.ts`（1/1）全部 PASS。
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --verbose`：**`AUDIT=PASS`**（`PROD_ZIG: +0 -0`、`SEED_NET=+0`、`EFF_RX_ZX=+231`、`unref=0`）。
