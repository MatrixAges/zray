---
name: blood-as-teacher
description: Blood as Teacher（以 Blood 为师）：覆盖 Blood 仓库全部直接可比基准（41 项 BVR+森林负载 + 5 组独立子系统套件：并发任务、gzip 编解码、CSV/正则/NDJSON 内核、Zoekt 三元组索引检索、10M 行 1BRC）、生成 Zig 代码第一性原理根因诊断方法，以及 BT-12..25 优化的绑定验收标准。
---

# Blood as Teacher（以 Blood 为师）

> **核心定位**：把 [blood/bench/](../../../blood/bench/) 下全部可直接对标的工作负载（**41 项 `BVR` + 64×64 森林/LRU** 与 **5 组独立子系统套件**）纳入双语言同算法、逐比特校验的自动化对照体系，将所有第一性原理优化建议（`BT-10`、`BT-12..25`）**死死绑定到可复现的基准源码与量化达标标准**——基准不达标，对应优化不得勾选 `[x]`。

## 目录结构

- `blood_bench/`：基于同级仓库 [blood/bench/bvr](../../../blood/bench/bvr/) 的 Blood 41 项对照套件（`package.blood`、`main.blood`、`extra_rows.blood`、`extra_rows_a.blood`、`forest_lru.blood`）。
- `zray_bench/`：41 项同算法、零越界写法的纯 ZX/RX 对照实现（`pkg.yaml`、`main.rx`、`dispatch*.zx`、`rows/*.zx`）。
- `subsystems/blood_sub/` 与 `subsystems/zray_sub/`：5 组独立子系统对照套件：
    1. `tasks_par`（基于 [blood/bench/tasks](../../../blood/bench/tasks/)：`tasks_par_packed` 与 `tasks_par_nested`，黄金校验和 `12639980123957711825`）
    2. `compress_gzip`（基于 [blood/bench/compress](../../../blood/bench/compress/)：`1 MiB` 合成文本与二进制的 gzip 编解码 4 项）
    3. `wasm_kernels`（基于 [blood/bench/wasm](../../../blood/bench/wasm/) 原生宿主态：SHA-256 校验夹具下 `csv_parse_18k`、`csv_count_18k`、`regex_teddy_16`、`json_ndjson_64k` 与 `json_ndjson_dom`）
    4. `zoekt_trigram`（基于 [blood/bench/zoekt](../../../blood/bench/zoekt/)：`8,192` 文档构建与 12 条精确/大小写折叠/字符类检索，含每查询延迟与 `p90`/`p99`）
    5. `brc_10m`（基于 [blood/bench/1brc](../../../blood/bench/1brc/)：`10,000,000` 行约 `138 MB` 流式解析/聚合/UTF-8 排序单线程与多核并行，逐字节 SHA-256 对齐）
- `scripts/run_bench.py` 与 `scripts/run_subsystems.py`：隔离构建与测量脚本。所有构建缓存、二进制、夹具、`inspect/*.zig` 与 JSON 结果全部写入 `tmp/blood-as-teacher-lab/`，不在 `skills/` 内保留构建产物。

### 明确排除的不可直测目录（`blood/bench/`）

下列 Blood 基准依赖 zray 刻意不提供或不同生态的前提，已核实排除出直接对标矩阵：`bsqlite`（C FFI SQLite）、`ui` / `tui-stack`（终端 UI 渲染器）、`blood-test`（Blood 自身测试框架）、`ingress` / `concurrency-arena` / `scheduler-eval`（Blood 绿色协程/通道/调度器压测）、`compress` 中的 `zstd` / `brotli` 项（zray `std:compress` 目前仅含 deflate/zlib/gzip）、`everyday`（依赖 Blood HTTP/SQLite/MemFs 桩的应用集成套件）、`jsonbench`（外部 `dtolnay` 仓库夹具）。

---

## 快速命令

```bash
# 1. 跑通全部 41 项 BVR+森林基准
python3 skills/blood-as-teacher/scripts/run_bench.py

# 2. 按优化条目跑 41 项中对应分组并校验达标（耗时 <= 1.06x Blood，RSS <= 1.50x Blood）
python3 skills/blood-as-teacher/scripts/run_bench.py --group BT-22 --assert-target

# 3. 编译并顺序隔离跑通 5 组子系统基准套件
python3 skills/blood-as-teacher/scripts/run_subsystems.py

# 4. 按优化条目跑子系统对应分组并校验达标
python3 skills/blood-as-teacher/scripts/run_subsystems.py --skip-build --group BT-24 --assert-target

# 5. 导出生成 Zig 代码到 tmp/blood-as-teacher-lab/inspect/ 做根因核查
python3 skills/blood-as-teacher/scripts/run_subsystems.py --skip-build --emit-zig tasks_par,gzip_bench,csv_bench,json_ndjson_bench,zoekt_index,zoekt_search,brc_10m
```

---

## 实测基线（macOS arm64，Blood `v0.0.19` vs `zxc` `fast`/`safe`）

### A. 核心 27 项非 SIMD + 森林/LRU 基准

全部 27 项经 `/usr/bin/time -l` 顺序孤立采集，三方校验和 `0` 偏差：

| 工作负载             | Blood 中位耗时 | `zray fast` 中位耗时 | `fast / Blood` | `zray safe` 中位耗时 |  Blood RSS | `zray fast` RSS | `zray safe` RSS | 一致 `u64` 校验和      |
| :------------------- | -------------: | -------------------: | -------------: | -------------------: | ---------: | --------------: | --------------: | :--------------------- |
| `vec_sum_i64`        |       0.327 ms |             0.897 ms |          2.74x |             0.897 ms |  32.48 MiB |       32.45 MiB |       32.64 MiB | `4345562413545316847`  |
| `vec_index_write`    |       0.883 ms |         **0.882 ms** |      **1.00x** |             0.882 ms |   2.00 MiB |        2.03 MiB |        2.20 MiB | `585`                  |
| `vec_push_pop`       |       1.961 ms |            19.518 ms |          9.95x |            20.126 ms | 186.48 MiB |      117.59 MiB |      117.77 MiB | `7999998000000`        |
| `vec_push`           |       1.921 ms |            17.624 ms |          9.17x |            18.595 ms | 186.48 MiB |      117.61 MiB |      117.80 MiB | `511`                  |
| `bytes_push`         |       0.910 ms |            17.965 ms |         19.75x |            18.799 ms |   6.95 MiB |       21.34 MiB |       21.50 MiB | `4000128`              |
| `str_push`           |       0.450 ms |             5.207 ms |         11.57x |             5.259 ms |   1.97 MiB |       42.61 MiB |       42.78 MiB | `203624`               |
| `u64_to_str`         |      17.172 ms |            58.377 ms |          3.40x |            67.163 ms |  32.47 MiB |       32.50 MiB |       32.67 MiB | `8048202122250759841`  |
| `vec_sort_u64`       |       0.606 ms |             4.989 ms |          8.24x |             8.389 ms |   2.09 MiB |       12.73 MiB |       12.89 MiB | `16704508262310475366` |
| `vec_sort_str`       |       1.298 ms |         **0.998 ms** |      **0.77x** |             1.117 ms |   2.03 MiB |        6.23 MiB |        6.42 MiB | `7950942634379697200`  |
| `heapsort`           |      48.318 ms |        **46.968 ms** |      **0.97x** |            48.894 ms |   9.97 MiB |       25.97 MiB |       26.14 MiB | `12501212581290341983` |
| `particles`          |      85.357 ms |        **59.671 ms** |      **0.70x** |            65.355 ms |   2.08 MiB |        2.34 MiB |        2.52 MiB | `3184925146738312960`  |
| `nbody`              |      54.881 ms |            68.690 ms |          1.25x |            69.140 ms |   1.94 MiB |        1.97 MiB |        2.14 MiB | `7590811516298630182`  |
| `hashmap`            |       2.510 ms |             2.960 ms |          1.18x |             2.940 ms |  20.03 MiB |       86.02 MiB |       86.19 MiB | `14051425449198887717` |
| `map_u64_lookup`     |       0.309 ms |             1.787 ms |          5.79x |             2.147 ms |   9.11 MiB |       16.14 MiB |       19.23 MiB | `13369913820321557215` |
| `map_insert_u64`     |      12.448 ms |           116.639 ms |          9.37x |           103.293 ms |   2.34 MiB | **1318.27 MiB** | **1385.31 MiB** | `4199424`              |
| `map_str_insert`     |       0.902 ms |             5.535 ms |          6.14x |             5.529 ms |  22.69 MiB |       58.95 MiB |       72.34 MiB | `6898234883196532076`  |
| `map_count_words`    |       5.578 ms |            54.026 ms |          9.68x |            52.696 ms |   2.08 MiB |        2.05 MiB |        2.20 MiB | `8069`                 |
| `nested_map_vec_mut` |       3.560 ms |            20.555 ms |          5.77x |            23.296 ms |   7.38 MiB |  **597.59 MiB** |  **597.81 MiB** | `11007074721065753643` |
| `ast_enum_fold`      |       2.535 ms |             3.266 ms |          1.29x |             3.171 ms |   4.25 MiB |        5.56 MiB |        5.75 MiB | `8146892985291328775`  |
| `closure_hof_chain`  |       0.663 ms |             3.777 ms |          5.70x |             4.164 ms |   5.78 MiB |       33.17 MiB |       33.34 MiB | `512388086628231246`   |
| `fails_propagate`    |       1.685 ms |             5.557 ms |          3.30x |             6.083 ms |   1.92 MiB |        1.97 MiB |        2.14 MiB | `6118373315698586992`  |
| `diff_10k`           |       1.935 ms |             2.562 ms |          1.32x |             2.764 ms |   8.30 MiB |       32.28 MiB |       32.45 MiB | `8842405553188482456`  |
| `bitset_and`         |       0.048 ms |             0.084 ms |          1.76x |             0.092 ms |   5.58 MiB |        7.94 MiB |        8.12 MiB | `2502005`              |
| `arena_alloc_20k`    |       0.295 ms |         **0.313 ms** |      **1.06x** |             0.297 ms |   2.58 MiB |        3.81 MiB |        4.00 MiB | `4157623800711223101`  |
| `str_join`           |      11.087 ms |        **11.314 ms** |      **1.02x** |            12.501 ms |   1.94 MiB |       65.58 MiB |       65.77 MiB | `1578049624353074157`  |
| `alloc_churn_mixed`  |      15.181 ms |        **12.954 ms** |      **0.85x** |            16.319 ms |   2.53 MiB |  **709.95 MiB** |  **710.12 MiB** | `9191024116632253036`  |
| `forest_lru_64x64`   |      12.876 ms |     **3,101.604 ms** |    **240.88x** |         3,979.322 ms |  17.64 MiB |       87.39 MiB |       88.83 MiB | `12251306639844429737` |

### B. 扩展 15 项 `BVR` + GH Archive 负载（完成 42/42 全覆盖，三方与黄金校验和 `0` 偏差）

| 工作负载                 | Blood 中位耗时 | `zray fast` 中位耗时 | `fast / Blood` | `zray safe` 中位耗时 | Blood RSS | `zray fast` RSS | 一致 `u64` 校验和      |
| :----------------------- | -------------: | -------------------: | -------------: | -------------------: | --------: | --------------: | :--------------------- |
| `bytes_eq`               |       0.136 ms |         **0.137 ms** |      **1.00x** |             0.241 ms | 18.08 MiB |       18.08 MiB | `9223373140015448499`  |
| `str_split_lines`        |       0.709 ms |         **0.739 ms** |      **1.04x** |             1.015 ms |  6.83 MiB |        8.36 MiB | `9352197010912807835`  |
| `str_to_u64`             |       0.754 ms |             1.670 ms |          2.22x |             1.865 ms |  8.23 MiB |        7.02 MiB | `2382595327351457276`  |
| `hex_encode`             |       0.119 ms |         **0.086 ms** |      **0.72x** |             0.432 ms |  8.11 MiB |       16.09 MiB | `6391549689468165448`  |
| `hex_decode`             |       0.255 ms |             0.701 ms |          2.75x |             0.728 ms |  8.12 MiB |       20.09 MiB | `269523081`            |
| `json_parse`             |       1.376 ms |             1.768 ms |          1.28x |             1.981 ms | 14.34 MiB |       35.25 MiB | `6145850015119858939`  |
| `blake3_16mb`            |       4.206 ms |             7.321 ms |          1.74x |             7.393 ms | 18.12 MiB |       18.09 MiB | `5492782376953613958`  |
| `sha256_16mb`            |       4.802 ms |            29.404 ms |          6.12x |            29.803 ms | 18.06 MiB |       18.06 MiB | `43103942432057300`    |
| `interner_100k`          |       0.455 ms |         **0.318 ms** |      **0.70x** |             0.309 ms |  8.50 MiB |       10.09 MiB | `335537939388404528`   |
| `service_dispatch`       |       6.259 ms |             7.088 ms |          1.13x |             5.370 ms |  1.97 MiB |        1.94 MiB | `1238993384745835304`  |
| `bytes_find_any`         |      16.784 ms |         **9.640 ms** |      **0.57x** |            19.629 ms | 10.06 MiB |       10.09 MiB | `2665056380124614941`  |
| `utf8_validate_16mb`     |       1.047 ms |             1.590 ms |          1.52x |             1.794 ms | 18.08 MiB |       18.08 MiB | `590477235768142688`   |
| `f64_parse_and_fmt`      |       4.683 ms |             5.275 ms |          1.13x |             5.364 ms |  2.81 MiB |        2.83 MiB | `12830139582734319371` |
| `wire_varint_codec`      |       7.846 ms |            19.261 ms |          2.45x |            20.762 ms | 15.53 MiB |       23.48 MiB | `4667030636082247010`  |
| `gh_archive_online_scan` |       8.699 ms |         **5.608 ms** |      **0.64x** |             5.711 ms |  9.86 MiB |        8.41 MiB | `7598850805868259483`  |

### C. 5 组独立子系统套件实测基线（全部 100% 校验/SHA-256 一致）

1. **并行任务 / Gzip / Wasm 宿主内核**：

| 套件            | 工作负载           | Blood 中位耗时 | `zray fast` 中位耗时 | `fast / Blood` | `zray safe` 中位耗时 | Blood RSS | `zray fast` RSS | 一致校验和 / 备注                                                           |
| :-------------- | :----------------- | -------------: | -------------------: | -------------: | -------------------: | --------: | --------------: | :-------------------------------------------------------------------------- |
| `tasks_par`     | `tasks_par_packed` |       1.045 ms |             1.251 ms |          1.20x |             1.121 ms | 15.11 MiB |       34.50 MiB | `12639980123957711825`（全对）                                              |
| `tasks_par`     | `tasks_par_nested` | `trap main:87` |             2.513 ms |              — |             2.548 ms |         — |       36.55 MiB | `12639980123957711825`（Blood 自身因主线程+池线程 `used > width` 断言中断） |
| `compress_gzip` | `gzip_enc_text`    |       4.445 ms |             5.172 ms |          1.16x |             5.400 ms |  4.78 MiB |        5.75 MiB | `4503601531137911`（141,450B vs 153,687B）                                  |
| `compress_gzip` | `gzip_dec_text`    |       0.148 ms |             0.486 ms |          3.29x |             0.545 ms |  4.44 MiB |        9.69 MiB | `4503601531137911`                                                          |
| `compress_gzip` | `gzip_enc_bin`     |       4.794 ms |             8.526 ms |          1.78x |             8.320 ms |  5.03 MiB |        7.20 MiB | `4503600302234551`（409,595B vs 413,996B）                                  |
| `compress_gzip` | `gzip_dec_bin`     |       0.692 ms |             0.952 ms |          1.38x |             1.110 ms |  4.70 MiB |       10.19 MiB | `4503600302234551`                                                          |
| `wasm_kernels`  | `csv_parse_18k`    |       0.238 ms |             0.681 ms |          2.86x |             0.959 ms |  2.95 MiB |       10.62 MiB | `13248063396657084256`（`std:csv` 无非转义流，已还原转义计数）              |
| `wasm_kernels`  | `csv_count_18k`    |       0.124 ms |         **0.085 ms** |      **0.69x** |             0.207 ms |  2.92 MiB |        5.02 MiB | `17577162451458092539`（zray 更胜 Blood）                                   |
| `wasm_kernels`  | `regex_teddy_16`   |       0.476 ms |         **0.312 ms** |      **0.66x** |             0.321 ms |  6.59 MiB |        6.64 MiB | `16875476589529824599`（zray 更胜 Blood）                                   |
| `wasm_kernels`  | `json_ndjson_64k`  |       5.449 ms |            12.588 ms |          2.31x |            14.101 ms |  7.98 MiB |        7.92 MiB | `1914450096090144537`（`ondemand`；DOM 版 `19.283 ms`）                     |

2. **Zoekt 三元组索引与 12 条检索（`8,192` 文档，命中数 12/12 全致：`0, 1, 0, 265, 265, 8, 65, 1, 482, 8192, 2048, 192991`）**：
    - **建索引**：Blood `150.89 ms`（`310.91 MiB`）vs `zray fast` `385.47 ms`（`649.33 MiB`，`2.55x` / `2.09x` RSS）、`safe` `629.28 ms`
    - **检索整体分位**：Blood `med=8.77 us` / `p90=390.19 us` / `p99=831.11 us` vs `zray fast` **`med=4.13 us`（`0.47x`，7/12 条查询反超 Blood！如 `q4` `11.60` vs `24.03 us` = `0.48x`、`q5` `4.35` vs `19.23 us` = `0.23x`）**，但 `p90=1,007.71 us`、`p99=2,459.17 us`（`safe med=4.36 us`）；唯一极端离群 `q8`（`@@` 两字节全扫 482 命中）：Blood `390.19 us` vs `zray fast` **`2,459.17 us`（`6.30x`）**（其余 `q10` `15.61` vs `12.93 us` = `1.21x`、`q11` `1,007.71` vs `831.11 us` = `1.21x`）。
3. **1BRC（10,000,000 行 ~138 MB，逐字节 SHA-256 100% 一致）**：
    - 单线程：Blood `39.2 ms`（min `37.6 ms`, `136.81 MiB`）vs `zray fast` `374.3 ms`（**`9.55x`**, `156.92 MiB`）、`zray safe` `378.0 ms`（`157.06 MiB`）
    - 并行（12 核）：Blood `14.0 ms`（min `13.9 ms`, `141.92 MiB`）vs `zray fast` `65.8 ms`（**`4.70x`**, `158.19 MiB`）、`zray safe` `66.5 ms`（`158.31 MiB`）

---

## 核心优化与具体基准绑定矩阵（不达标不得勾选 `[x]`）

| 优化编号                       | 改造内容（编译器 / 运行时 / 缓存 / 标准库）                                                                                                                               | 绑定的具体基准源码（`zray_bench/` 或 `subsystems/zray_sub/`）                                                                               | 验证命令                             | 当前代表差距                                                                                                            | 量化达标线（双门槛同时过）                                                      |
| :----------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------------------------------------------------------------------------------------------ | :----------------------------------- | :---------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------ |
| **`BT-10`**                    | 字段级读写摘要、跨私有函数线性独占透传与早退释放借用（含 `visits.zig` 聚合切片边界修复）                                                                                  | `subsystems/zray_sub/rows/zoekt_search.zx`（`scanExact` / `q8`）                                                                            | `run_subsystems.py --group BT-10`    | `zoekt_q8` `2,459.17 us` vs `390.19 us`（`6.30x`）                                                                      | `<= 1.06x` Blood；12/12 命中一致                                                |
| **`BT-12`**（+`AR-16`）        | 静态区间与差分边界证明（含掩码定界 `table[x & 1023]` 与静态 LUT 越界消除）                                                                                                | `rows/{vec_sum,vec_index_write,heapsort,particles,nbody,hashmap,bitset_and,str_to_u64}.zx`；`gzip_bench.zx`                                 | `run_bench.py` & `run_subsystems.py` | `vec_sum_i64` 2.74x、`bitset_and` 1.76x、`gzip_dec_text` 3.29x、`gzip_enc_bin` 1.78x                                    | 全组耗时 `<= 1.06x` Blood；RSS `<= 1.50x`                                       |
| **`BT-13`**                    | 编译器缓存层：两级 64×64 稀疏基数内容寻址森林 + 数组索引 `O(1)` 双向链表 256 MiB LRU                                                                                      | `rows/build_forest.zx`、`rows/forest_lru.zx`                                                                                                | `run_bench.py --group BT-13`         | `3,101.6 ms` vs `12.88 ms`（`240.88x`）；87.39 vs 17.64 MiB                                                             | `<= 1.06x` Blood；RSS `<= 1.50x`                                                |
| **`BT-14`**                    | 24B SSO（`<= 23B` 内联 + 高字节 niche）+ 模板整数转串免空前后缀 `concat` 快路径                                                                                           | `rows/{u64_to_str,str_push,str_join,vec_sort_str,map_str_insert,f64_parse_and_fmt}.zx`                                                      | `run_bench.py --group BT-14`         | `u64_to_str` 3.40x、`str_push` 11.57x、`map_str_insert` 6.14x                                                           | 全组耗时 `<= 1.06x` Blood；RSS `<= 1.50x`                                       |
| **`BT-15`**                    | `CAP_LIMIT`（`1<<48`）切片 niche + `packed_variants` 枚举打包 + `<= 16B` 小值寄存器 ABI                                                                                   | `rows/{ast_enum_fold,eval_ast,fails_step,fails_propagate,diff_10k,json_parse}.zx`                                                           | `run_bench.py --group BT-15`         | `ast_enum_fold` 1.29x、`fails_propagate` 3.30x、`json_parse` 1.28x                                                      | 全组耗时 `<= 1.06x` Blood；RSS `<= 1.50x`                                       |
| **`BT-16`**                    | 真 `O(1)` `Map.delete`、`& mask`、快哈希、`<=16` 小表、`64B` 对齐、内联 `push`、整数 MSD 基数排序                                                                         | `vec_push*`、`bytes_push`、`vec_sort_u64`、`map_*`、`wire_varint_codec`、`forest_lru`；`zoekt_index`/`brc_10m`                              | `run_bench.py` & `run_subsystems.py` | `bytes_push` 19.75x、`vec_sort_u64` 8.24x、`map_insert_u64` 9.37x、`zoekt_build` 2.55x                                  | 全组耗时 `<= 1.06x` Blood；RSS `<= 1.50x`                                       |
| **`BT-17`**                    | 循环 scratch rewind + 分级线程本地 Slab（`32B/64B` 16KiB slab + `<=4KiB` 空闲链表）                                                                                       | `alloc_churn_mixed`、`map_insert_u64`、`nested_map_vec_mut`、`str_join`、`json_parse`；`zoekt_index`/`gzip_*`                               | `run_bench.py` & `run_subsystems.py` | `map_insert_u64` 1318 vs 2.3 MiB、`alloc_churn_mixed` 710 vs 2.5 MiB、`zoekt_build` 649 MiB                             | 峰值 RSS 压降至 Blood 同级（`<= 1.50x`）且耗时 `<= 1.06x`                       |
| **`BT-18`**                    | 全量 41 项 `BVR`+森林 + 5 组独立子系统套件常态化回归门                                                                                                                    | 全部 `zray_bench/` 与 `subsystems/zray_sub/`                                                                                                | 两脚本均带 `--assert-target`         | 全部 41+5 套件                                                                                                          | 全量过线且校验和/SHA-256 100% 一致                                              |
| **`BT-19`**                    | 编译器自动列式 SoA 布局 + 业务可用扁平索引池 / 有界 LRU                                                                                                                   | `rows/{particles,nbody,arena_alloc_20k,forest_lru,ast_enum_fold}.zx`                                                                        | `run_bench.py --group BT-19`         | `nbody` 1.25x、`ast_enum_fold` 1.29x                                                                                    | 全组 `<= 1.06x` Blood；RSS `<= 1.50x`                                           |
| **`BT-20`**                    | 高阶链式流式融合（`.filter().map().reduce()` 单遍降级，消解中间数组分配）                                                                                                 | `rows/closure_hof_chain.zx`                                                                                                                 | `run_bench.py --group BT-20`         | `3.777 ms` / `33.17 MiB` vs `0.663 ms` / `5.78 MiB`（5.70x）                                                            | `<= 1.06x` Blood 且 RSS `<= 1.50x`                                              |
| **`BT-21`**                    | `Map` 槽位原地更新与单次哈希 upsert/modify 降级（消解 `copy(existing)` + 二次探测）                                                                                       | `rows/{nested_map_vec_mut,map_count_words,interner_100k}.zx`；`subsystems/zray_sub/rows/brc_10m.zx`                                         | `run_bench.py` & `run_subsystems.py` | `nested_map_vec_mut` 5.77x（598 MiB）、`interner_100k` 17.93x、`brc_10m_single` 9.55x                                   | 全组 `<= 1.06x` Blood 且 RSS `<= 1.50x`                                         |
| **`BT-22`**                    | 纯叶子计算/SIMD/解码函数自动 `inline`、死 `Allocator` 裁剪与循环不变 SIMD 查表常量提升                                                                                    | `rows/{utf8_validate_16mb,hex_decode,str_to_u64}.zx`；`subsystems/zray_sub/rows/gzip_bench.zx`                                              | `run_bench.py` & `run_subsystems.py` | `utf8_validate_16mb` 1.52x、`hex_decode` 2.75x、`str_to_u64` 2.22x、`gzip_dec_text` 3.29x                               | 全组 `<= 1.06x` Blood 且 RSS `<= 1.50x`                                         |
| **`BT-23`**                    | `std:simd` 硬件 SHA-256（`FEAT_SHA256`/`SHA-NI`）与 4-chunk 并行 NEON/AVX2 BLAKE3 原语                                                                                    | `rows/{sha256_16mb,blake3_16mb}.zx`                                                                                                         | `run_bench.py --group BT-23`         | `sha256_16mb` `6.12x`（29.404 vs 4.802 ms）、`blake3_16mb` `1.74x`                                                      | 全组 `<= 1.06x` Blood 且 RSS `<= 1.50x`                                         |
| **`BT-24`**                    | `parallelMap` 持久工作窃取线程池、每线程并发 Slab/Arena、`[][]T` 描述符循环零重建与 `__zx_pm_work_N`                                                                      | `subsystems/zray_sub/rows/{tasks_par,tasks_par_nested,tasks_par_nested_row,brc_10m}.zx`                                                     | `run_subsystems.py --group BT-24`    | `tasks_par_packed` `1.20x` / `2.28x` RSS、`brc_10m_par` `4.70x`                                                         | 全组 `<= 1.06x` Blood 且 RSS `<= 1.50x`                                         |
| **`BT-25`**                    | 只读零拷贝 `mmap`、ASCII 边界 `string.slice` 免检与 `std:csv`/`json`/`compress` 流式零物化                                                                                | `subsystems/zray_sub/rows/{brc_10m,csv_bench,json_ndjson_bench,gzip_bench}.zx`                                                              | `run_subsystems.py --group BT-25`    | `brc_10m` 9.55x/4.70x、`csv_parse_18k` 2.86x/3.60x、`json_ndjson_64k` 2.31x、`gzip_dec` 3.29x                           | 全组 `<= 1.06x` Blood 且 RSS `<= 1.50x`                                         |
| **`BT-30`**（`CM-1..4` `[x]`） | 内置 `Map`/`Set` 单块 64B 对齐列式拆列（`keys`+`vals`+按需 `hashes`/`val_caps`）+ `.values`/`.keys` 零拷贝视图 + `.filter().value.length` 零分配 4 路 `@Vector` SIMD 计数 | `rows/{gh_archive_online_scan,map_u64_lookup,map_insert_u64,map_str_insert,map_count_words,nested_map_vec_mut,interner_100k,forest_lru}.zx` | `run_bench.py --group BT-30`         | **已全量过线**：`gh_archive_online_scan` `5.608 vs 8.699 ms`（`0.64x`，RSS `8.41 vs 9.86 MiB`），全组 8/8 `0.60x–0.81x` | `gh_archive_online_scan` 与全组 `<= 1.06x` Blood、RSS `<= 1.50x`、扫描 `0` 分配 |

---

## 生成 Zig 源码实证沉淀（关键子系统根因）

1. **`zoekt_q8`（`@@` 全扫 `2,459 us` vs `390 us` = `6.30x`）**：尽管 Zoekt 中位查询 `4.13 us` 已反超 Blood `8.77 us`，但 `zoekt_search.zig:1126` 显示 `scanExact(..., hits0)` 被当成借用参数，在 `8,192` 个文档的循环内每次调用 `zx.copy(hits0)` 克隆全量命中列表导致 `O(D×H)` 二次方拷移（属 `BT-10` 跨私有函数线性独占透传缺陷）。
2. **`tasks_par_packed` / `tasks_par_nested` / `brc_10m_par`（`parallelMap` 运行时与代码生成）**：`tasks_par.zig:1520-1695` 每次调用现场创建并销毁多达 32 个 OS 线程，所有 worker 通过单把自旋锁 `SyncedAllocator` 争抢调用方单调 Arena（造成 `2.28x` RSS 与锁争抢）；`brc_10m.zig:60-89` 迭代 `[][]T` 每步重分配外层描述符数组；同一 `.zx` 含 2 个或嵌套 `.parallelMap` 时均生成重名 `fn __zx_pm_work_1` 致编译失败（`BT-24`）。
3. **`brc_10m`（`374.3` vs `39.2 ms` = `9.55x`；并行 `65.8` vs `14.0 ms` = `4.70x`）**：`fs.readText` 整文件拷入堆并全量扫描 UTF-8（Blood 为 `32 MiB` 只读 `mmap`），热循环每行调用 `string.slice(pos, semi)` 触发 **2,000 万次** `InvalidUtf8Boundary` 字节检查，再叠 `Map<string, u64>` 的 `Wyhash` + `@rem` 取模（`BT-16`/`BT-21`/`BT-25`）。
4. **`compress_gzip`（`gzip_dec_text` `3.29x`、`gzip_enc_bin` `1.78x`）**：`inflate/gzip.zx:14` 无视 RFC 1952 尾标 `ISIZE`（传 `size_hint: 0`）且 Arena 跨轮滞留 `6 × 1.13 MiB` 缓冲（`2.18x` RSS）；`block_fast.zx` 在 `dist < 16` 退化逐字节复制、`litlen_table[& 1023]` / `dist_table[& 511]` 均保留越界分支、`deflate` 每次循环下标查静态 LUT 亦带越界分支与 Arena 重分配（`BT-12`/`BT-17`/`BT-22`/`BT-25`）。
5. **`csv_parse_18k`（`2.86x` / `3.60x` RSS）与 `json_ndjson_64k`（`2.31x`）**：`std:csv` 仅提供两阶段全量 DOM（分配 `indexes`/`fields`/`row_starts`/`unescape_buf` 约 `6 MB`，且强制折叠 `""` 丢失原始 span 长度）；`std:json/ondemand` 每行在调用方 Arena 分配独立 Stage-1 索引数组（`BT-17`/`BT-25`）；另查明聚合元素切片类型参数（`extractDomRec(members: JsonMember[])`）会触发编译器 `visits.zig:466` `ownership body visit failed: IndexOutOfBounds`。
6. **`sha256_16mb`（`6.12x`）、`blake3_16mb`（`1.74x`）、`utf8_validate_16mb`（`1.52x`）、`hex_decode`（`2.75x`）**：`std:crypto.sha256` 跑软件标量 64 轮并按值传 112B 上下文，`std:simd` 缺硬件 SHA-256 与 4 块并行 BLAKE3 原语（`BT-23`）；`checkUtf8` 与 `nibbles` 未标 `inline` 且经 `*const` 传帧，导致循环每 64B 重复重建多份 `Vec<u8, 16>` 查表常量（`BT-22`）。
