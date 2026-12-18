# zray 高性能 SIMD 工具链与标准库全链路整合方案

> **配套参考实现与基准套件**：[skills/simd-toolchain-benchmark/SKILL.md](../skills/simd-toolchain-benchmark/SKILL.md)（独立纯 Zig `0.17.1` 参考库 [zsimd](../skills/simd-toolchain-benchmark/zsimd/src/root.zig) · 自动化基准脚本 [run_bench.py](../skills/simd-toolchain-benchmark/scripts/run_bench.py)）
> **前置语言底座**：复用并衔接 [zx_simd_json_plan.md](zx_simd_json_plan.md) 中的 `SJ-1`（无溢出位运算 / 回绕算术 / `mulWide64` / 小端字读）、`SJ-2`（`Vec<T, N>` 值语义向量与 `tbl`/`tbx`/`addp`/shuffle 原语）及 `SJ-3`（独占可写预分配缓冲）。

---

## 1. 全景评估结论与三批迁移策略

围绕“编译器全链路 + 标准库高频能力”，我们在既有 `packages/simd`（已具备 SwissTable SIMD 探测哈希表、密集 `DenseBitSet`/`SimdBitSet`、`blake3`、`SimdScanner`）基础上对其余候选组件进行工程落地评估：

| 候选方向                                                  | 对应现状与增量                                                                                  | 结论与分批                                         |
| :-------------------------------------------------------- | :---------------------------------------------------------------------------------------------- | :------------------------------------------------- |
| **`simdutf` UTF-8/16/32 + Base64/Hex**                    | 补齐 `core/utf8.zig` 非 ASCII 标量退化及 `std:encoding` 标量 Base64/Hex                         | **第一批 · 纯 Zig/RX+ZX 原生实现 (`ST-1`)**        |
| **`StringZilla` 字符串/内存扫描原语**                     | 补齐 `LineMap` 换行偏移表、字符计数、`ByteSet` 256B `tbl` 匹配、大小写与稀有字节对子串检索      | **第一批 · 纯 Zig/RX+ZX 原生实现 (`ST-2`)**        |
| **`rapidhash` + SWAR 关键字**                             | 在 64B–1MB 块级吞吐反超 `Wyhash` 近 2 倍；SWAR `u64` 关键字表提速 2.46x                         | **第一批 · 纯 Zig/RX+ZX 原生实现 (`ST-3`)**        |
| **`fast_float` + `Dragonbox`**                            | 补齐 `std:float` 解析与最短无错浮点格式化，替代标量 `std.fmt`                                   | **第一批 · 纯 Zig/RX+ZX 原生实现 (`ST-4`)**        |
| **向量化 PRNG + 运行时 CPU/FMV 分派**                     | `Xoshiro256++` 4 路/8 路向量填充达标量 `std.Random` 的 2.6x–3.85x；支持启动一次探测与多版本分派 | **第一批 · 纯 Zig/RX+ZX 原生实现 (`ST-5`/`ST-6`)** |
| **Compaction 词法、`simdcsv`、`CRoaring`、`libdeflate`**  | 需在 `SJ-1..3` 落地后按完整子系统逐项对齐/移植或受控静态接入                                    | **第二批 (`ST-7..ST-10`)**                         |
| **Vectorscan 移位掩码正则 + 内建 `memcpy`/`memcmp` 降级** | 复杂 DFA 状态机编译与后端特化内建降级，排在完全自举收口后期                                     | **第三批 (`ST-11..ST-12`)**                        |

---

## 2. 第一批独立纯 Zig 实测与 C++ 原版对标证据

在 Apple M6（`arm64` NEON + AES/PMULL）上通过 `run_bench.py --assert-no-regression` 执行三方同框实测（所有纯 Zig 逻辑零 C++ 依赖、零 LLVM 退化）：

| 基准项                                    | C++ Upstream (GB/s) | Pure Zig `zsimd` (GB/s) |         Zig Stdlib (GB/s) | 对比结论                                                                                           |
| :---------------------------------------- | ------------------: | ----------------------: | ------------------------: | :------------------------------------------------------------------------------------------------- |
| `validate_ascii_canada` (`simdutf`)       |             137.447 |             **133.834** |                         — | 达 C++ 原版 **97.4%**（峰值 140.46）                                                               |
| `validate_utf8_canada` (`simdutf`)        |             138.167 |             **132.404** |                         — | 达 C++ 原版 **95.8%**（与 C++ 同量级）                                                             |
| `validate_utf8_twitter` (`simdutf`)       |              56.721 |              **56.527** |                     4.121 | 达 C++ **99.7%**，较 stdlib 快 **13.72x**                                                          |
| `validate_utf8_cjk_1mb` (`simdutf`)       |              17.380 |              **16.428** |                     3.934 | 达 C++ **94.5%**，较 stdlib 快 **4.18x**                                                           |
| `count_utf8_twitter` (`simdutf`)          |              86.064 |             **146.934** |                         — | **1.71x** C++（60 轮 4×16B `u8` 批累加零溢出）                                                     |
| `utf8_to_utf16_canada` (`simdutf`)        |              31.856 |              **37.507** |                         — | **1.18x** C++（16B ASCII 快路径直接窄化拓宽）                                                      |
| `utf8_to_utf32_canada` (`simdutf`)        |              20.583 |              **24.604** |                         — | **1.19x** C++                                                                                      |
| `base64_encode_1mb` (`simdutf`)           |              28.930 |              **22.084** |                     4.531 | 较 stdlib 快 **4.87x**（达 C++ 76%）                                                               |
| `base64_decode_1mb` (`simdutf`)           |              22.904 |               **9.320** |                     6.020 | 较 stdlib 快 **1.55x**（3 组非重叠 16B 写回；后续接入 NEON `ld4`/`tbl4` 内建可进一步追平 22 GB/s） |
| `count_newlines_gsoc` (`StringZilla`)     |              26.860 |             **127.874** |                         — | **4.76x** C++（批量 4×60 轮 `@Vector` 累加对比逐命中 `find_byte`）                                 |
| `find_substr_gsoc_miss` (`StringZilla`)   |              30.101 |              **48.629** |                     5.625 | **1.62x** C++、较 stdlib 快 **8.65x**                                                              |
| `find_substr_twitter_all` (`StringZilla`) |              33.782 |              **41.982** |                     4.550 | **1.24x** C++、较 stdlib 快 **9.23x**                                                              |
| `find_byteset_twitter` (`StringZilla`)    |               3.338 |               **2.657** |                         — | 达 C++ **79.6%**（256B 零误报双 `tbl16` 精准命中）                                                 |
| `rapidhash_short_16B` (`rapidhash`)       |              22.968 |              **16.740** |         31.503 (`Wyhash`) | 注：`rapidhash` 16B 固定混洗略重于 `Wyhash`；48B+ 迅速反超                                         |
| `rapidhash_bulk_64kb` (`rapidhash`)       |              84.987 |              **84.709** |                         — | 达 C++ **99.7%**                                                                                   |
| `rapidhash_bulk_1mb` (`rapidhash`)        |              83.789 |              **81.745** |         42.217 (`Wyhash`) | 达 C++ **97.6%**，较 `Wyhash` 快 **1.94x**                                                         |
| `swar_keywords_4k` (ZX 关键字表)          |                   — |               **4.635** | 1.881 (`StaticStringMap`) | 较基线跳表快 **2.46x**（单次 `u64` 加载掩码 switch）                                               |
| `parse_canada_floats` (`fast_float`)      |               3.022 |               **2.214** |                     2.109 | 较 stdlib 快 **1.05x**，完全通过 5,033 条 Oracle 逐位验证                                          |
| `format_canada_floats` (`dragonbox`)      |               2.488 |               **2.196** |                     1.250 | 达 C++ **88.3%**、较 stdlib 快 **1.76x**，通过 6,000+ 条 Oracle                                    |
| `prng_xoshiro8x_1mb` (8 路并行)           |                   — |              **18.976** |      4.924 (`Xoshiro256`) | 较标量 `std.Random` 快 **3.85x**（双 4 路寄存器零溢出）                                            |

**全矩阵验证与汇编核查**：

- Zig 测试：`Debug`（无外置 Oracle 自动跳过/自检）、`ReleaseSafe`（含全套 Oracle）、`ReleaseFast`（含全套 Oracle）全通过；
- 交叉编译：`x86_64-linux-gnu` 基线与 `x86_64_v3`（AVX2）双目标零错误编过；
- 汇编检查：`xcrun objdump -d` 确认核心循环直接发射 `umaxv.16b`、`tbl.16b`、`eor.16b`，无标量回退。

### 2.1 `ST-6` 第一批 RX/ZX 全链路实测验收结果（Apple Silicon 同机空闲隔离对比）

完成 `ST-1..5` 与 `CT-3` 后，通过 `run_bench.py --skip-tests --pause 3.0 --assert-no-regression` 执行三方隔离对比，全部 **30/30** 算子达到同机纯 Zig `zsimd` `>= 94%`（最低 `94.79%`，全绿 `PASS`）：

- **UTF & 编解码（`ST-1`）**：`validate_ascii_canada` `131.864 GB/s`（`97.67%`）、`validate_utf8_canada` `132.446 GB/s`（`98.20%`）、`validate_utf8_twitter` `60.311 GB/s`（`105.58%`）、`count_utf8_twitter` `139.870 GB/s`（`94.79%`）、`count_utf16_twitter` `74.313 GB/s`（`138.95%`）、`utf8_to_utf16_canada` `45.074 GB/s`（`118.33%`）、`base64_encode_1mb` `29.357 GB/s`（`131.66%`）、`base64_decode_1mb` `19.554 GB/s`（`209.32%`）、`hex_encode_1mb` `46.774 GB/s`（`112.03%`）、`hex_decode_2mb` `27.326 GB/s`（`144.90%`）。
- **字节扫描（`ST-2`）**：`count_newlines_gsoc` `126.886 GB/s`（`99.10%`）、`build_line_offsets_gsoc` `84.057 GB/s`（`107.56%`）、`find_substr_gsoc_miss` `46.672 GB/s`（`95.87%`）、`find_substr_twitter_all` `40.137 GB/s`（`95.64%`）、`find_byteset_twitter` `2.517 GB/s`（`95.23%`）、`to_lower_ascii_twitter` `81.370 GB/s`（`95.33%`）。
- **哈希 & 关键字（`ST-3`）**：`short_8B/16B/32B` 分别 `15.615` / `31.282` / `23.125 GB/s`（`178.19%` / `177.71%` / `115.91%`）、`bulk_64kb` `81.512 GB/s`（`99.91%`）、`bulk_1mb` `81.034 GB/s`（`98.46%`）、`swar_keywords_4k` `5.299 GB/s`（`119.25%`）。
- **浮点与 PRNG（`ST-4`/`ST-5`）**：`parse_canada_floats` `2.521 GB/s`（`114.69%`）、`format_canada_floats` `2.234 GB/s`（`100.78%`）、`xoshiro4x_fill_1mb` `32.574 GB/s`（`247.50%`）、`xoshiro8x_fill_1mb` `37.247 GB/s`（`196.19%`）。
- **测试矩阵**：`test-standard-utf`、`test-standard-bytes-scan`、`test-standard-hash`、`test-standard-rand`、`test-standard-float`（6,213 Dragonbox + 5,033 `fast_float`）、`test-standard-json`（448 Oracle）、`test-simd-{vectors,semantics}`、`test-writable-buffers`、`zsimd` Debug/Oracle 与 `x86_64` / `x86_64_v3` 交叉编译全绿。

---

## 3. 整合进 zray 的 RX/ZX 架构设计（严格遵循架构红线）

> **边界约束**：零新增 `memory.write*` / 原子 / `mutable_opaque` 越界写法；ZX 只承担无副作用原子内核与静态查找表，RX 负责多阶段流水线编排与跨目标能力派发；不引入独立 runtime 层或动态库加载。

### 第一批：`ST-1`–`ST-6`（依托 `SJ-1..3` 落地后按完整模块垂直接入）

1. **`ST-1`（`std:utf` 与 `std:encoding` SIMD UTF/Base64/Hex）**
    - ZX 层：在 `packages/std/src/{utf,encoding}/` 实现 `Vec<u8, 16>` / `Vec<u8, 64>` `validateAscii`、`validateUtf8`（lookup4 三表并行）、`countUtf8`/`countUtf16`、`utf8ToUtf16Le`/`utf16LeToUtf8`/`utf8ToUtf32`、Base64/Hex 编解码原语（复用 `SJ-2` `tbl16` 与 `SJ-3` 预分配缓冲）。
    - RX 层：编排多阶段校验与转码流水（如先 `validateAscii` 快路径短路 → 非 ASCII 时走 lookup4 + 转码块），消除 `core/utf8.zig` 遇非 ASCII 即跌回标量的问题。
2. **`ST-2`（`std:bytes` 与编译器 `LineMap` 字符串扫描原语）**
    - ZX 层：实现 `ByteSet` 双 `tbl16` 256 字节零误报掩码、`countScalar` 64 字节批累加、`buildLineOffsets`（一次性生成 `u32` 行起始偏移数组）、稀疏稀有字节对 `indexOf` 与 ASCII `toLower`/`toUpper`。
    - RX/编译器整合：`compiler` 源码行号表构建直接接入 `buildLineOffsets`（替代逐字节换行扫描）。
3. **`ST-3`（`std:hash.rapidhash` 与编译器前端 SWAR 关键字识别）**
    - ZX 层：复用 `SJ-1` `mulWide64` 与 `readU32Le`/`readU64Le` 在纯 ZX 实现 `rapidhash` / `rapidhashMicro` / `rapidhashNano`；在编译器词法后端以 `readU64Le` 掩码跳表实现 `zray` 全关键字匹配。
    - 状态/接口：无共享可变状态，标识符驻留池直接以值语义调用 `rapidhashNano` + 既有 SIMD SwissTable。
4. **`ST-4`（`std:float` 解析与 `Dragonbox` 最短格式化）**
    - ZX 层：将 `zsimd/src/{float_parse,dragonbox,dragonbox_tables}.zig` 整体迁为纯 ZX 模块，替代 `packages/std/src/float.zig` 标量实现。
    - 协同收益：`std:json`（`SJ-4`）的数值解析与反序列化转串直接共用同一套 `fast_float` + `Dragonbox` ZX 内核，消除双份查找表。
5. **`ST-5`（`std:rand` 向量化 Xoshiro256++ 与运行时 FMV 派发能力）**
    - ZX 层：以纯值双 4 路 `Vec<u64, 4>` 实现 `Xoshiro256++` 批量字节生成（状态通过返回值显式推进，禁止 `mutable_opaque` 可变指针逃逸）。
    - RX + `genz` 层：在 `genz` 落地轻量编译期多版本（`@simd_hot` / `baseline`, `avx2`, `neon`）与进程首次调用只读 CPU 特性探测（`DetectRuntime`），RX `<Dispatch>` 按硬件档位绑定纯函数指针。
6. **`ST-6`（第一批整批回归与性能不退化验收）**
    - 运行 `skills/simd-toolchain-benchmark/scripts/run_bench.py` 与 `zray` 侧 E2E 基准，核验 `packages/std` 与 `compiler` 整合后相对独立 `zsimd` 基准不退化（在从第一性原理充分挖掘编译器与算法优化空间、确认已无明显继续优化空间的前提下，允许纯 RX/ZX 实现相对同机独立纯 Zig 参考实现 `zsimd` 存在 **≤ 6% 的性能误差**，即达到同机 `zsimd` 实测的 **≥ 94%** 即视作达标，不要求逐项反超；参考底线：`validate_utf8 >= 120 GB/s`、`count_newlines >= 100 GB/s`、`rapidhash_1mb >= 75 GB/s`、`dragonbox >= 2.0 GB/s`、`xoshiro8x >= 16 GB/s`）。

### 第二批：`ST-7`–`ST-10`（紧随 `ST-6` 独立试点+按模块推进）

- **`ST-7`（Compaction SIMD 词法扫描器）**：借鉴 `Accelerated-Zig-Parser` 思路，在 `compiler` 词法前端构建 64 字节并行空白/注释/引号/标识符边界位图，配合 `@ctz` 向量压缩跳过非 token 区间。
- **`ST-8`（`std:csv` SIMD 解析器）**：参考 `simdcsv`，直接复用 `SJ-2` 的 `pclmulqdq`/`pmull` 引号奇偶掩码 + 结构逗号索引，在纯 RX/ZX 实现高速 RFC 4180 CSV 读取。
- **`ST-9`（压缩位图 `CRoaring` 原生容器）**：在 `packages/simd/src/bitset.zig` 与编译器数据流/干涉图分析中引入 Array / Bitmap / Run 三容器 Roaring 结构与 NEON/AVX2 集合运算。
- **`ST-10`（`std:compress` SIMD DEFLATE / Zlib / Gzip）**：参照 `libdeflate` 思路落地 SIMD 最长匹配查找与多路并行哈夫曼解码（或先期以 `pkg` 受控静态封装 `libdeflate` C 内核并做基准对比，再视收益决定是否纯 ZX 移植）。

### 第三批：`ST-11`–`ST-12`（收口后期专项）

- **`ST-11`（`std:regex` 移位掩码 SIMD NFA/DFA）**：参考 `Vectorscan` 基于 `tbl`/`pshufb` 的向量移位掩码多模式匹配，彻底免疫 ReDoS。
- **`ST-12`（编译器前端 `memcpy`/`memcmp` 尺寸分级降级）**：在 `genz` 对定长/可静态界定字节复制与比较按阈值自动展开为单指令向量移动或大块非临时流循环。
