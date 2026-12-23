---
name: blood-as-teacher
description: Blood as Teacher（以 Blood 为师）：面向普通非 SIMD 代码的 27 项同构基准套件（26 项 Blood BVR 核心负载 + 64x64 稀疏森林与 O(1) 有界 LRU）、生成 Zig 代码根因诊断方法，以及 BT-12..21 编译器硬件布局与代码生成优化的绑定验收标准。
---

# Blood as Teacher（以 Blood 为师）

> **核心定位**：剥离 SIMD 专项内核光环，用一套 **100% 纯标量、零 SIMD 特调、三方校验和逐比特一致** 的 27 项基准套件，把每一项关于内存布局、缓存行对齐、字符串/数组表示、哈希表、静态边界证明与分配器复用的改进建议（`BT-12..21`），**死死绑定到可复现的基准源码与量化达标标准**——基准不达标，对应优化不得勾选 `[x]`。

## 目录结构

- `blood_bench/`：基于同级仓库 [blood/bench/bvr](../../../blood/bench/bvr/) 移植的 Blood 参考套件：
    - `package.blood`：包清单（`bvr_cmp`）
    - `main.blood` + `extra_rows.blood`：26 项官方 `BVR` 纯非 SIMD 工作负载（含 `opaque` 防常量折叠屏障）
    - `forest_lru.blood`：严格对齐 `compiler/store_v2/forest.blood` 与 `compiler/query/cache/blobs.blood` 的 `forest_lru_64x64`（`65,536` 记录两级 64×64 稀疏目录 + `500,000` 查询 + `2 MiB` 上限数组索引双向链表 LRU）
- `zray_bench/`：同算法、零越界写法的纯 ZX/RX 对照实现：
    - `pkg.yaml`、`main.rx`、`dispatch.zx`、`dispatch_ext.zx`、`dispatch_ext2.zx`、`mix.zx`、`fold.zx`、`i64_bits.zx`、`u64_bits.zx`
    - `rows/`：27 项核心工作负载逐模块源码（见下表映射）
- `scripts/run_bench.py`：隔离构建与测量脚本。所有构建缓存、可执行文件、导出的 `.zig` 诊断源码与 `results.json` 全部写入 `--scratch-dir`（默认 `tmp/blood-as-teacher-lab`，零构建产物残留于 `skills/`）。

---

## 快速命令

```bash
# 1. 全量编译（Blood + zray fast + zray safe）并在孤立进程下顺序跑完全部 27 项基准
python3 skills/blood-as-teacher/scripts/run_bench.py

# 2. 按优化条目验证对应分组基准是否达标（耗时 <= 1.06x Blood，RSS <= 1.50x Blood）
python3 skills/blood-as-teacher/scripts/run_bench.py --group BT-16 --assert-target

# 3. 仅重测指定行（跳过重编译）
python3 skills/blood-as-teacher/scripts/run_bench.py --skip-build --only map_insert_u64,nested_map_vec_mut

# 4. 导出指定工作负载的生成 Zig 代码到 tmp/blood-as-teacher-lab/inspect/ 做根因核查
python3 skills/blood-as-teacher/scripts/run_bench.py --skip-build --emit-zig vec_sum_i64,closure_hof_chain,nested_map_vec_mut
```

---

## 当前 27 项纯非 SIMD 实测基线（macOS arm64，Blood `v0.0.19` vs `zxc` `fast`/`safe`）

全部 27 项均经 `/usr/bin/time -l` 顺序孤立采集，三方校验和 `0` 偏差，25 项官方 BVR 黄金校验和 100% 吻合：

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

---

## 核心优化与具体基准绑定矩阵（不达标不得勾选 `[x]`）

| 优化编号                | 改造内容（编译器 / 运行时 / 缓存）                                                                | 绑定的具体基准源码（`zray_bench/`）                                                                                                                                                           | 验证命令（`run_bench.py`）      | 当前基线 vs Blood                                                                                         | 量化达标线（双门槛同时过）                                                                  |
| :---------------------- | :------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------ | :-------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------ |
| **`BT-12`**（+`AR-16`） | 静态区间与差分边界证明，消除循环 `IndexOutOfBounds` 早期退出释放 LLVM 向量化                      | `rows/vec_sum.zx`、`rows/vec_index_write.zx`、`rows/heapsort.zx`、`rows/particles.zx`、`rows/nbody.zx`、`rows/hashmap.zx`、`rows/bitset_and.zx`                                               | `--group BT-12 --assert-target` | `vec_sum_i64` 2.74x、`bitset_and` 1.76x、`nbody` 1.25x、`hashmap` 1.18x                                   | 全组耗时 `<= 1.06x` Blood；RSS `<= 1.50x`；校验和 100% 一致                                 |
| **`BT-13`**             | 编译器缓存层：两级 64×64 稀疏基数内容寻址森林 + 数组索引 `O(1)` 双向链表 256 MiB LRU              | `rows/build_forest.zx`、`rows/forest_lru.zx`                                                                                                                                                  | `--group BT-13 --assert-target` | 3,101.6 ms vs 12.88 ms（240.88x）；87.39 vs 17.64 MiB                                                     | `forest_lru_64x64` `<= 1.06x` Blood；RSS `<= 1.50x`；校验和 `12251306639844429737`          |
| **`BT-14`**             | 24B SSO（`<= 23B` 内联 + 高字节 niche）+ 模板整数转串免空前后缀 `concat` 快路径                   | `rows/u64_to_str.zx`、`rows/str_push.zx`、`rows/str_join.zx`、`rows/vec_sort_str.zx`、`rows/map_str_insert.zx`                                                                                | `--group BT-14 --assert-target` | `u64_to_str` 3.40x、`str_push` 11.57x、`map_str_insert` 6.14x                                             | 全组耗时 `<= 1.06x` Blood；`str_join`/`str_push` RSS `<= 1.50x`                             |
| **`BT-15`**             | `CAP_LIMIT`（`1<<48`）切片 niche + `packed_variants` 枚举打包 + `<= 16B` 小值寄存器 ABI           | `rows/ast_enum_fold.zx`、`rows/eval_ast.zx`、`rows/fails_step.zx`、`rows/fails_propagate.zx`、`rows/diff_10k.zx`                                                                              | `--group BT-15 --assert-target` | `ast_enum_fold` 1.29x、`fails_propagate` 3.30x、`diff_10k` 1.32x                                          | 全组耗时 `<= 1.06x` Blood；RSS `<= 1.50x`                                                   |
| **`BT-16`**             | 真 `O(1)` `Map.delete`、`& mask`、快哈希、`<=16` 小表、`64B` 对齐、内联 `push`、整数 MSD 基数排序 | `rows/vec_push_pop.zx`、`rows/vec_push.zx`、`rows/bytes_push.zx`、`rows/vec_sort_u64.zx`、`rows/map_u64_lookup.zx`、`rows/map_insert_u64.zx`、`rows/map_count_words.zx`、`rows/forest_lru.zx` | `--group BT-16 --assert-target` | `bytes_push` 19.75x、`vec_sort_u64` 8.24x、`map_insert_u64` 9.37x、`map_u64_lookup` 5.79x                 | 全组 11 项全部 `<= 1.06x` Blood；RSS `<= 1.50x`                                             |
| **`BT-17`**             | 循环 scratch rewind + 分级线程本地 Slab（`32B/64B` 16KiB slab + `<=4KiB` 空闲链表）               | `rows/alloc_churn_mixed.zx`、`rows/str_join.zx`、`rows/str_push.zx`、`rows/map_insert_u64.zx`、`rows/diff_10k.zx`、`rows/nested_map_vec_mut.zx`                                               | `--group BT-17 --assert-target` | `map_insert_u64` 1318 vs 2.3 MiB、`alloc_churn_mixed` 710 vs 2.5 MiB、`nested_map_vec_mut` 598 vs 7.4 MiB | 峰值 RSS 压降至 Blood 同级（`<= 1.50x`）且耗时 `<= 1.06x`                                   |
| **`BT-18`**             | 全量 27 项纯非 SIMD 硬件布局常态化回归门                                                          | `dispatch.zx` + `dispatch_ext.zx` + `dispatch_ext2.zx` + `rows/*.zx`                                                                                                                          | `--assert-target`               | 全 27 项（见上表）                                                                                        | 27/27 全部过线且校验和 100% 一致                                                            |
| **`BT-19`**             | 编译器自动列式 SoA 布局 + 业务可用扁平索引池 / 有界 LRU                                           | `rows/particles.zx`、`rows/nbody.zx`、`rows/arena_alloc_20k.zx`、`rows/forest_lru.zx`、`rows/ast_enum_fold.zx`                                                                                | `--group BT-19 --assert-target` | `particles` 0.70x、`nbody` 1.25x、`arena_alloc_20k` 1.06x、`ast_enum_fold` 1.29x                          | 全组 `<= 1.06x` Blood；RSS `<= 1.50x`                                                       |
| **`BT-20`**             | 高阶链式流式融合（`.filter().map().reduce()` 单遍降级，消解中间数组分配）                         | `rows/closure_hof_chain.zx`                                                                                                                                                                   | `--group BT-20 --assert-target` | 3.777 ms / 33.17 MiB vs 0.663 ms / 5.78 MiB（5.70x）                                                      | `closure_hof_chain` `<= 1.06x` Blood 且 RSS `<= 1.50x`（生成代码无中间 `reserveExclusive`） |
| **`BT-21`**             | `Map` 槽位原地更新与单次哈希 upsert/modify 降级（消解 `copy(existing)` + 二次探测）               | `rows/nested_map_vec_mut.zx`、`rows/map_count_words.zx`                                                                                                                                       | `--group BT-21 --assert-target` | `nested_map_vec_mut` 5.77x（597.6 MiB）、`map_count_words` 9.68x                                          | 两项同时 `<= 1.06x` Blood；`nested_map_vec_mut` RSS `<= 1.50x`                              |

---

## 第一性原理防偏航原则（严禁头疼医头）

实测发现的 9 类差距本质上只源于 **4 个编译器与运行时结构性问题**。后续推进任何 `BT-*` 优化时**严禁在基准 `.zx` 代码里写绕过技巧，也严禁给单个用例/单个模式打特判补丁**——必须从本质机制动手，让所有普通写法天然提速：

1. **内存生命周期本质解法（`BT-17`）**：告别函数级单调 `Arena` 不回收，建立**逃逸分层 + 线性所有权确定性 Drop**——一切不逃出作用域/循环迭代的任意对象统走次级 Scratch 帧，线性独占值在覆写/离域时确定性 Drop 交还分级线程本地 Slab（`32B/64B` 16KiB slab + `<=4KiB` 空闲链表）。
2. **中端统一规划与通用去中间化（`BT-12`/`BT-14`/`BT-15`/`BT-19`/`BT-20`）**：补齐**统一值表示与 ABI 规划器**（24B SSO + 48-bit niche + 紧凑联合 + `<=16B` 寄存器 ABI + 纯函数裁剪死 `Allocator` + 封闭作用域自动 SoA）、**全函数静态边界/溢出证明器**以及**通用单消费流式去中间化 Deforestation**（涵盖任意生产者-消费者序列融合及模板空段裁剪，而非写死单个链式组合）。
3. **路径级线性独占穿透（`BT-10` + `BT-21`）**：把独占所有权从变量根级别下推到 `a[i].f` 与 `Map` 槽位 `m[k]`，消除读取整行重装写回和同键二次哈希+整桶 `copy`。
4. **内建原语渐近复杂度与硬件对齐（`BT-16` + `BT-13`）**：真 `O(1)` `Map.delete`、`& bucket_mask`、整数/短键快哈希、控表与数据 `64 B` 对齐、`<=16` 小表快路径、内联 `push` + 整数 `O(N)` 基数排序，再在此底座上落地 64×64 稀疏森林与 `O(1)` 有界 LRU。

---

## 生成 Zig 源码核查沉淀（实证明细）

1. **`vec_sum_i64` 为何慢 `2.74x`**：哪怕 `lim = min(n, words.len)` 且是 `--optimize fast`，循环体里每一步仍生成 `if (i >= words.len) return error.IndexOutOfBounds`，潜在早期异常出口直接阻止 LLVM 自动向量化和展开。
2. **`vec_sort_u64` 为何慢 `8.24x` 而 `vec_sort_str` 更快**：`u64[].sort()` 降级成了比较排序 `std.mem.sortUnstable(u64, ..., zx_compare_5)`，而 Blood 对 `u64` 走 `O(N)` 8-bit MSD 基数排序（32 以内切插入排序）。
3. **`closure_hof_chain` 为何慢 `5.70x`**：`filter -> map -> reduce` 在 `closure_hof_chain.zig` 里严格物化成了三个独立 `while` 循环和两次中间堆分配（`noinline reserveExclusive`），3 倍 L3 访存带宽。
4. **`nested_map_vec_mut` 为何内存爆到 `597.6 MiB`（`81x`）与 `map_count_words` 慢 `9.68x`**：每次 `m.get(k)` + `copy(existing)` + `m.set(k, v)` 都要跑两次 `Wyhash`、两次 `@rem` 取模除法，还整份克隆旧数组留在 Arena 里。
5. **`u64_to_str` 为何慢 `3.40x`**：虽已走迭代微 arena `rewindRetainingCapacity`（RSS 对齐 32.5 MiB），但单参数模板 `` `${x}` `` 依然调用了三切片 `std.mem.concat(allocator, u8, { "", digits, "" })`，多走一次堆分发拷贝与 vtable 虚调用。
6. **`map_insert_u64` 为何慢 `9.37x` 且占 `1,318 MiB` RSS（Blood 仅 `2.34 MiB`）**：函数级 Arena 从不回收死去的短期局部哈希表，叠加上每次 `set` 的 `@rem` 取模、通用 `Wyhash` 和三指针分离扩容。
7. **`fails_propagate` 为何慢 `3.30x`**：递归函数每层按值传 `24 B` 输入结构体（超过 ARM64 `16 B` 寄存器上限走栈传递）并附带未使用的 `std.mem.Allocator` 胖指针。
