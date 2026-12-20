# ZX 正式 SIMD/位运算/可写缓冲能力补齐与纯 RX/ZX 高性能 `std:json` 执行方案

> **目标读者**：`/goal` 主控与语言/标准库执行者  
> **创建日期**：2026-12-17  
> **状态**：已定案并**置顶优先**安排至 [todos_self_hosted.md](todos_self_hosted.md)（`SJ-1`–`SJ-5`，紧随当前在途波次之后，先于剩余 `SH-0`..`SH-6`；提前收编原 `FS-2` 的 SIMD 向量、原生位运算/回绕宽乘与可写缓冲语言特性）  
> **参考实现与自动化基准套件**：[simd-json-benchmark](../skills/simd-json-benchmark/SKILL.md)（`zsimdjson/`、`cpp_bench/bench.cpp`、`zray_bench/`、`scripts/run_bench.py`）  
> **相关红线与前置方案**：[AGENTS.md](../AGENTS.md)、[WAY.md](../WAY.md)、[packages/simd/README.md](../packages/simd/README.md)、[zx_state_hooks_plan.md](zx_state_hooks_plan.md)

---

## 1. 背景、实测基线与瓶颈诊断

### 1.1 实测环境与第一阶段纯 Zig 参照结果（Apple M6 · ARM64 NEON）

独立于 `zray` 仓库主线的纯 Zig `0.17.1` SIMD 参考实现已落地于 [zsimdjson](../skills/simd-json-benchmark/zsimdjson/src/root.zig)，在 Apple M6（ARM64 NEON + PMULL/AES，Zig `0.17.1` `ReleaseFast -Dcpu=native`，对比同机 `clang++ -O3 -std=c++20 -march=native` 编译的 C++ `simdjson` 与当前工作区 `zxc build --mode app --optimize fast` 编译的纯 ZX `std:json`）实测结果如下：

1. **正确性与跨架构验证（全部通过）**：
    - 完整通过上游 `simdjson-data` 全部 **448** 个测试文件（`jsonchecker` 60+、`minefield` 300+、`jsonexamples` 22 份真实载荷），SIMD 与标量参考路径结构索引逐位一致，校验和与 C++ `simdjson` 逐字相符；
    - 完整通过移植自 `zimdjson` 的单元测试、乱序键结构体解析测试、`packages/test/tests/standard/json/execution_test.zig` 兼容测试（含零拷贝切片、128 层深度限制、全路径 `checkAllAllocationFailures` 零泄漏）；
    - `x86_64-linux-gnu` 基线与 `x86_64_v3`（AVX2/SSSE3/PCLMUL）交叉编译全部通过；反汇编确认 Apple M6 热循环生成原生 `tbl.16b` / `tbx.16b` / `addp.16b` / `umaxv.16b` / `rbit`，无标量回退或寄存器溢出。

2. **四方实测吞吐对比表**（`zray_bench` 为本次真实编译运行现行 [packages/std/src/json/](../packages/std/src/json/index.zx) 的实测值；C++ 与 `zsimdjson` 同时给出空载稳态峰值区间与 12 核并发自编译期间的同台实测值）：

| 场景 / 数据集                                     |       C++ `simdjson`（空载 / 同台） |        纯 Zig `zsimdjson`（空载 / 同台） | Zig `std.json`（空载 / 同台） |      现行纯 ZX `zray std:json`（`--optimize fast` 实测） | 倍率差距（`zsimdjson` vs 现行 `zray`） |
| :------------------------------------------------ | ----------------------------------: | ---------------------------------------: | ----------------------------: | -------------------------------------------------------: | -------------------------------------: |
| UTF-8 校验（`canada.json` ASCII）                 |                  **122.6 GB/s** / — |              **130.1 GB/s** / 107.9 GB/s |                             — |                                     未暴露独立 SIMD 路径 |                                      — |
| UTF-8 校验（`twitter.json` 含多字节）             |                      — / 54.17 GB/s |                           — / 40.13 GB/s |                             — |                                                     同上 |                                      — |
| Stage 1 结构索引（`twitter` / `canada` / `gsoc`） |                     8.55–13.32 GB/s |    **11.75–14.06 GB/s** / 7.91–9.82 GB/s |                             — |                                           标量逐字节扫描 |                                      — |
| 扁平 Tape DOM（`twitter.json`）                   |                **5.98** / 5.56 GB/s |                **5.44–5.72** / 3.88 GB/s |              0.79 / 0.70 GB/s |                        **0.798–0.81 GB/s**（`791.8 us`） |                                **~7×** |
| 扁平 Tape DOM（`canada.json`）                    |                **2.13** / 1.95 GB/s |                     **2.30** / 1.44 GB/s |              0.46 / 0.41 GB/s |                      **0.60–0.641 GB/s**（`3,512.8 us`） |                              **~3.6×** |
| 扁平 Tape DOM（`citm_catalog.json`）              |                **6.75** / 6.57 GB/s |                **6.15–6.28** / 4.64 GB/s |              1.10 / 0.97 GB/s |                      **1.28–1.382 GB/s**（`1,250.0 us`） |                              **~4.5×** |
| 扁平 Tape DOM（`gsoc-2018.json`）                 |                **7.99** / 7.96 GB/s |                **8.02–8.25** / 5.15 GB/s |              0.69 / 0.62 GB/s |                      **0.708–0.78 GB/s**（`4,701.6 us`） |                       **~10.5×–11.6×** |
| 扁平 Tape DOM（`numbers.json`）                   |                **2.36** / 2.18 GB/s |                     **2.80** / 2.27 GB/s |                             — |                                                        — |                                      — |
| On-Demand（`twitter_partial_ordered`）            |                **8.40** / 8.03 GB/s |                     **8.16** / 7.64 GB/s |                             — |                                             尚无按需路径 |                                      — |
| On-Demand（`twitter_find_tweet`）                 |                   10.68 / 9.56 GB/s |                   **11.24** / 10.63 GB/s |                             — |                                             尚无按需路径 |                                      — |
| On-Demand（`canada_coords`）                      |                **1.96** / 0.83 GB/s |                     **2.00** / 1.57 GB/s |                             — |                                             尚无按需路径 |                                      — |
| **乱序键结构体（`twitter_partial_shuffled`）**    |            4.14 / 4.05 GB/s（重扫） |  **5.53–5.77** / 4.57 GB/s（编译期分发） |              0.89 / 0.72 GB/s |                        **0.55–0.560 GB/s**（`834.1 us`） |                        **~8.3×–10.3×** |
| 树形 `JsonValue` 解析（`twitter` / `canada`）     |                                   — | **3.10 / 1.42 GB/s**（同台 2.52 / 1.03） |              0.79 / 0.46 GB/s |                                   **0.798 / 0.641 GB/s** |                          **2.2×–3.9×** |
| `stringify`（`twitter` / `canada`）               |                                   — |        **3.04 / 1.10 GB/s**（同台 2.60） |                             — | **`stringify_value.zx` 应用构建报 `ownership-conflict`** |                                      — |
| `minify`（`twitter` / `canada`）                  | 17.32 / 29.22（同台 13.79 / 22.60） |  **13.25 / 27.86**（同台 10.72 / 22.87） |                             — |                                            尚无 `minify` |                                      — |

### 1.2 现行纯 ZX `packages/std/src/json/` 的五大性能与可用性瓶颈

基于对 [parse_value.zx](../packages/std/src/json/parse_value.zx)、[string.zx](../packages/std/src/json/string.zx)、[number.zx](../packages/std/src/json/number.zx) 与 [stringify_value.zx](../packages/std/src/json/stringify_value.zx) 的源码审计与 `zray_bench` 编译实测，瓶颈集中于五点：

1. **缺少向量扫描与阶段一结构索引**：`whitespace.zx`、`string.zx`、`number.zx` 与 `parse_value.zx` 均用单字节 `loop` 扫描，无法在 64 字节粒度并行分类 `ws`/`op`/引号/转义/UTF-8，吞吐受限于标量依赖链（`~0.56–1.38 GB/s`）。
2. **缺少零开销位运算与 128 位宽乘**：当前位运算必须通过 [integer.d.zx](../packages/std/interfaces/integer.d.zx) FFI（且 `shiftLeft` 每次都会检查溢出抛出 `IntegerOverflow`），也没有回绕算术（`+%` / `-%` / `*%`）与 `64×64→128` 无符号宽乘（`mulWide64`），导致 SWAR 8 位数字连读与 Eisel-Lemire 快速浮点解析无法用纯 ZX 表达，只能走 `float.parse64` FFI。
3. **缺少预分配可写局部缓冲区，被迫频繁分配与共享冲突**：`string.zx` 与 `stringify_value.zx` 反复调用 `s.output = s.output.concat(...).value` 与 `.push(...).value`。且实测用 `zxc build --mode app` 编译引用了 `json.stringify` 的真实应用时，现行 [stringify_value.zx](../packages/std/src/json/stringify_value.zx#L62-L100) 会在 `list.concat` / `list.push` 上触发 **5 处 `error[ownership-conflict]`**（`tests/standard/json/compile.zig` 只走了 `compiler.project.analyze` + `emitBundle` 未触发应用级唯一性检查）。
4. **重复 UTF-8 全量重扫**：`string.zx` 的 `chunk()` 每次切片都会重新调用 `encoding.sliceBytes` + `encoding.decodeUtf8`，而全文档一次性 SIMD lookup4 UTF-8 校验后，所有无转义切片（及整段字符串）实际只需一次 O(N/64) 校验。
5. **仅有递归通用 `JsonValue` 树**：缺少扁平 `u64[]` Tape DOM、零分配按需游标以及编译期乱序键跳表直写，业务读取只能先整棵树分配并构造并列列表。

### 1.3 红线约束（绝对不可违背）

- **纯 RX/ZX 实现 `std:json`**：整合进 `packages/std/src/json/` 时严禁回退手写 `.zig` JSON 解析/序列化桥，也不得在 `packages/std` 暴露 `mutable_opaque` 或 `zig:*` 导入（继续保持 `"kind": "source"`）。
- **语言特性通用化，禁全链路模板与透传**：`SJ-1`–`SJ-3` 补齐的是面向 `zray` 全语言与 `packages/simd`（见 [packages/simd/README.md](../packages/simd/README.md) 契约）的通用正交原语，经正规前端语法、类型检查、唯一性校验与 `genz` AST 原语落地；**严禁新增 `RawCode`、字符串拼接模板，亦严禁在编译器内塞入 JSON 专用内置函数**。
- **兼容性与 `-fno-llvm` 标量回退**：全部新向量原语必须在 Zig 非 LLVM 后端（`builtin.zig_backend != .stage2_llvm`）提供语义等价的标量降级，保证 `CB-1` 开发期 `-fno-llvm` 探针与全目标测试不被阻塞。

---

## 2. 总体分期与三大语言/编译器前置能力（`SJ-1`–`SJ-3`）

将原 `FS-2` 中面向通用计算与文本处理的 SIMD 向量、底层位/回绕/宽乘原语与受控可写缓冲前移为 **`SJ-1`–`SJ-3`** 三个高优阶段，每阶段均遵循 `WAY.md` **先小试点实测、再全仓扩展**：

### 2.1 `SJ-1`：原生位运算、回绕/饱和算术与 `64×64→128` 宽乘

| 能力类别               | ZX 语法与语义                                                                                                                                      | 目标类型与返回                                                                                                  | 重点改动模块（规划落点）                                                                                                                                              |
| :--------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 中缀/一元位运算        | `&`、`                                                                                                                                             | `、`^`、`~`、`<<`、`>>`                                                                                         | 整数与 `Vec<T, N>`；移位位数自动掩码或按位宽取模（不抛 `IntegerOverflow`）；严守 Test262 禁与 `&&`/`                                                                  |     | `/算术无括号混用 | `compiler/src/zx/frontend/lexer/`、`parser/expressions/prepare/operator.zx`、`core/src/expression_table/`、`compiler/src/zx/analysis/analyzer/expressions/operators/`、`genz/src/node.zig`、`genz/src/printer/` |
| 回绕/饱和算术          | `+%`、`-%`、`*%`、`- \|`（饱和减，`Vec<u8, 16>` 与无符号整数共用）                                                                                 | 无符号整数与整数向量，零溢出运行时分支                                                                          | 同上 + `packages/lint/`                                                                                                                                               |
| 位级/宽乘/小端字读内建 | `x.bitReverse`、`integer.mulWide64(a, b) -> { hi: u64, lo: u64 }`（或 `u64.mulWide(b)`）、`bytes.readU32Le(raw, pos)`、`bytes.readU64Le(raw, pos)` | `mulWide64` 映射 Zig `@as(u128, a) * @as(u128, b)` 拆分高低 64 位；小端读直接走 `std.mem.readInt(..., .little)` | `compiler/src/zx/analysis/analyzer/expressions/projections/builtin/scalar_builtin.zx`、`packages/std/src/bytes/`、`genz/src/analysis/expressions/evaluate/endianness` |

- **试点验证（`SJ-1` 收口门槛）**：用纯 ZX 重写 `zsimdjson/src/number.zig` 的 SWAR + Clinger + Eisel-Lemire 数值解析器（复用 `number_tables.zx`），在独立基准上验证数值解析吞吐与无舍入偏差通过 `numbers.json` 及全部 RFC 边界用例，确认对比 `zsimdjson` `number.zig` 无退化后再进入 `SJ-2`。

### 2.2 `SJ-2`：正式语言级 SIMD 向量 `Vec<T, N>` 与跨架构结构化降级

对齐 [packages/simd/README.md](../packages/simd/README.md) 预留的接口契约，新增不可变值语义内置向量类型 `Vec<T, N>`：

1. **类型系统与 `core/type_table` 建模**：
    - 支持元素标量 `T ∈ { u8, u16, u32, u64, i32, i64, f32, f64, bool }`，通道数 `N ∈ { 2, 4, 8, 16, 32, 64 }`（总位宽 64/128/256/512 bit）；
    - 在 `packages/core/src/type_table/` 扩展对应 `Kind.Vector`（复用固定 `(element_type_id, lanes)` 字段，保持值语义按 Zig `@Vector(N, T)` 传值/寄存器传参）。
2. **核心向量原语集合**（注：以下已按已落地的编译器实现校正早期草案语法，避免误用无效调用；通过内建方法与静态模块 `std:simd` 导出，零堆分配、零 `mutable_opaque`）：
    - **构造与访存**：`const v: Vec<T, N> = Vec.splat(val)`（调用省略 `<T, N>`，由目标类型推导；`Vec.from` 未实现）、`bytes.loadVec16(raw, pos)` / `bytes.loadVec32` / `bytes.loadVec64`（边界已由外层循环守卫）、`vec.storeInto(buf, pos)`；
    - **按道算术、位运算与比较**：`+` / `-` / `+%` / `-%` / `*%` / `saturatingSub` / `&` / `|` / `^` / `<<` / `>>`、`eq` / `ne` / `lt` / `lteq` / `gt` / `gteq` 返回 `Vec<bool, N>` 或 0/0xFF 掩码、`cond_vec.select(a, b)`（方法调用形式，而非全局 `select(cond_vec, a, b)`）；
    - **跨道置换与查表（`simdjson` 命脉）**：
        - `shufflePrev(cur, prev, count)`（编译期 `count`；映射 NEON `vextq_u8` / `@shuffle(u8, cur, prev, mask)`）；
        - `tableLookup16(table, idx)`（`idx >= 16` 归零；ARM64 生成 NEON `tbl.16b`、x86_64 SSSE3+ 生成 `pshufb`、非 LLVM/通用靶走 `for` 循环）；
        - `tableLookup16Or(base, table, idx)`（`idx >= 16` 保留 `base`；ARM64 生成 NEON `tbx.16b`，其余目标由 `@select` + `tableLookup16` 结构化组合）；
    - **规约与位掩码提取**：
        - `pairAdd(a, b)`（ARM64 生成 `addp.16b`）、`movemask16(v)`、`movemaskBulk64(v0, v1, v2, v3)`（ARM64 走 3 级 `addp` 归约至 `u64`，x86_64 走 `pmovmskb`）、`prefixXor64(mask)`（x86_64 PCLMULQDQ `pclmulqdq` / 其他架构 GPR 6 步异或移位）、零参数属性 `v.reduceMax` / `v.reduceOr` / `v.reduceAnd` / `v.reduceAdd`（无 `()`）。
3. **纯结构化 `genz` AST 生成（禁 `RawCode`）**：
    - 检查现行 [genz/src/node.zig](../packages/genz/src/node.zig#L51) 可见已预留 `Vector`、`splat`、`clz`、`ctz`、`popCount`、`byteSwap`、`bitCast`、`branchHint`、`abs`；在 `genz` AST 增量补齐少量结构化 SIMD/内置节点（如 `@select`、`@shuffle`、向量类型前缀 `@Vector(N, T)`、SIMD 扩展指令受控内置结构或 LLVM 目标内建节点）及 `printer` 渲染规则；
    - 当 `builtin.zig_backend != .stage2_llvm` 时，按 [packages/simd/README.md](../packages/simd/README.md) 契约自动降级为编译期标量路径。
4. **试点验证（`SJ-2` 收口门槛）**：用纯 ZX 写出 64 字节 SIMD UTF-8 lookup4 校验器，在 `canada.json` / `gsoc-2018.json` 与 `twitter.json` 上实测，确认 `objdump -d` 存在 `tbl.16b` / `umaxv.16b`，且吞吐达到 **`>= 120 GB/s`（ASCII 快路径）/ `>= 40 GB/s`（多字节 UTF-8）**。

### 2.3 `SJ-3`：预分配可写局部缓冲区、受控可信 UTF-8 转换与 `stage0` 晋升

1. **受唯一性校验保护的可写局部缓冲区原语**：
    - 局部独占缓冲构造：`const buf: T[] = Array.withCapacity(cap)` 与 `const buf: T[] = Array.filled(len, value)`（已按落地实现校正：调用省略 `<T>`，由目标类型推导；编译为 Zig `ArrayListUnmanaged` 栈上预分配句柄或已知精确大小切片分配，失败传播 `error.OutOfMemory` 且自带 `errdefer` 清理）；
    - 当 `genz/src/zx/uniqueness/` 静态证明局部缓冲具备**唯一可变所有权**（未逃逸至共享借用）且索引写入位于 `loop` 状态参数内（`s.buf[i] = val`）时，直接开放零开销原地写入以及 `buf.appendAssumeCapacity(v)`、`buf.appendSliceAssumeCapacity(slice)`、`buf.assumeCapacitySlice(len)`（用于写输出游标与扁平 `u32[]` Stage 1 索引、`u64[]` Tape 与未转义字符串重整，彻底消除逐字节 `.push` 重分配与类似现行 `stringify_value.zx` 的 `ownership-conflict`）。
2. **`std:` 内部受控可信 UTF-8 切片转换**：
    - 在前置调用经 SIMD lookup4 完成整块 UTF-8 合法性校验的前提下，在 `packages/std` 内部受保护模块提供 `encoding.trustValidatedUtf8Slice(bytes)`（外层非 `std:` 用户代码由编译器/lint 禁止直接越过校验构建未验证字符串，维持语言级内存与 UTF-8 安全不变式），避免 Stage 2 对每一个子串和容器重复遍历 UTF-8。
3. **三阶段不动点验收与 `stage0` 晋升**：
    - `SJ-1`–`SJ-3` 均属编译器语言能力波（走 `--diagnosis-gate`，与删 Zig 波隔离）；
    - 完成后跑通 Tier 2 三阶段不动点编译（`stage1 == stage2 == stage3` 位级一致）并晋升新 `stage0`，严格守住 **`zxc-bootstrap <= 13.00 MB`** 红线，同时验证 `SJ-1`–`SJ-3` 正反例回归测试及 `Stage 1` ZX 试点达到 **`>= 11.0 GB/s`**。

---

## 3. 纯 RX/ZX 高性能 `packages/std/src/json/` 架构蓝图（`SJ-4`）

### 3.1 RX 显式流水线编排 + ZX 原子计算分层

严格遵循“RX 显式表达阶段/依赖/短路、ZX 承担内聚原子计算、绝不做空壳转发”规范，将 [zsimdjson](../skills/simd-json-benchmark/zsimdjson/src/root.zig) 验证过的架构直接映射为纯 RX/ZX 模块（保持 `packages/std/modules.json` `"kind": "source"`，`entry: "src/json/index.rx"` 或保持 `index.zx` 统一重导出）：

- **RX 编排层**：
    - `parse.rx`：`<Call fn="./whitespace/trim_empty" />` → `<Call fn="./stage1/scan_unpadded" />`（64B SIMD UTF-8 + 结构索引）→ `<Call fn="./value/materialize" />` → `<Return />`
    - `try_parse.rx`：封装容错路由（除 `OutOfMemory` 传播外，其余解析错误折叠为 `null`）
    - `parse_tape.rx`：Stage 1 索引输出 → Tape 状态机构建扁平 `TapeDocument`（`u64[]`）
    - `parse_typed.rx`：Stage 1 → 编译期生成的长度 + 最高区分度字节跳表直写目标类型（取代逐字段重扫，彻底消除乱序字段性能悬崖）
    - `stringify.rx` / `stringify_pretty.rx` / `minify.rx`：深度校验与容量预估 → SIMD 转义/表压缩写出 → 可信 UTF-8 结果输出
- **ZX 原子内核层**（单文件 `≤ 360` 行，零注释）：
    - `stage1/`：64 字节块扫描、进位传播转义识别 `findEscaped`、引号奇偶前缀异或 `prefixXor`、延迟引号起止结构过滤、4+2 展开 `rbit`/`clz`/`ctz` 位图写出、SIMD lookup4 UTF-8 合并与安全零填充尾部处理（复用共享缓冲区，无需为输入额外 `alloc + memcpy` 64 字节）；
    - `number/` + `number_tables.zx`：SWAR 8/4 位数块读取、Clinger 精确小数快路径、Eisel-Lemire + 651×2 `power_of_five_128` 查表与 `mulWide64` 128 位幂乘、RFC 8259 严格数字文法校验与极少数高精度回退（`std:float.parse64`）；
    - `string/`：32 字节（2×16B）SIMD 反斜杠/引号/控制符定位、`tableLookup16` 与控制字符检查，无转义字符串直接返回原输入零拷贝子切片，带转义字符串一次线性写入预分配缓冲并解码 `\uXXXX` 代理对；
    - `tape/` & `ondemand/`：`u64` 扁平 Tape 标签编码（零每节点堆分配）、256 项 `skip_depth_delta` 跳表游标；
    - `value/`：Stage 1 索引直通迭代式 128 层栈构建现有 `JsonValue` / `JsonMember`（兼容现行导出结构，同时避免深度 > 128 时的递归栈开销）；
    - `stringify/` & `minify/`：修复现行 [stringify_value.zx](../packages/std/src/json/stringify_value.zx) 的 `ownership-conflict`，用预分配独占写入缓冲 + 16 字节 SIMD 转义扫描输出紧凑/格式化 JSON，并以 256 项 `thintable` + `tableLookup16` SIMD 压缩算法实现零分配上限的 `minify`。

### 3.2 完整兼容契约与扩展 API

1. **100% 向后兼容既有 `std:json` 契约**（必须全部通过 [execution_test.zig](../packages/test/tests/standard/json/execution_test.zig) 与 `--mode app` E2E 测试）：
    - 保持现有导出类型与入口：`JsonValue`、`JsonMember`、`PrettyOptions`、`parse`、`tryParse`、`stringify`、`stringifyPretty`；
    - 严格维持 6 种精确解析错误：`DepthLimitExceeded`、`InvalidJson`、`InvalidUnicodeEscape`、`OutOfMemory`、`UnexpectedEndOfInput`、`UnexpectedToken`，以及 `stringify` 的 `NonFiniteNumber` / `DepthLimitExceeded`；
    - 无转义字符串 key 与 value **必须零拷贝借用输入字符串切片内存**（`ptr >= src_start && ptr + len <= src_end`）；
    - `-0.0` 序列化输出 `"0"`；`PrettyOptions.indent` 钳制至 `@min(indent, 8)`；嵌套深度精确允许 128 层、第 129 层报错；全路径 `checkAllAllocationFailures` 零泄漏。
2. **新增高性能 API**：`parseTape`、`iterate`（按需游标）、`parseTyped`（乱序键 O(1) 编译期静态分发）与 `minify`。

---

## 4. 先试点再扩面的执行路线与不退化验收门禁（`SJ-5`）

严格按 [WAY.md](../WAY.md) 拆为 5 个串并行受控的渐进步骤（每步实施前先检查并更新独立计划文件，不与编译器大删 Zig 波混编）：

1. **`SJ-1`（位运算 / 回绕 / `mulWide64`）**：先补编译器操作符与内建 -> `number.zx` SWAR + Eisel-Lemire 试点对比通过。
2. **`SJ-2`（`Vec<T, N>` SIMD 原语）**：先落 16B `Vec<u8, 16>`、`tableLookup16`、`shufflePrev`、`reduceMax`/`reduceOr` + NEON/AVX2/标量降级 -> `utf8.zx` lookup4 试点实测 ≥ `120 GB/s`。
3. **`SJ-3`（可写局部缓冲 + 可信 UTF-8 切片 + `stage0` 晋升）**：落独占 `withCapacity`/原地写与结构索引试点实测 ≥ `11.0 GB/s` -> 跑通 Tier 2 三阶段不动点并晋升 `stage0`（`zxc-bootstrap <= 13.00 MB`）。
4. **`SJ-4`（`packages/std/src/json/` 纯 RX/ZX 重写）**：先以 `JsonValue` + `stringify` 试点替换跑通 `test-standard-json` 并彻底修复 `stringify_value.zx` 的 `zxc build --mode app` `ownership-conflict`；确认无回退后再扩面补齐 `tape`、`ondemand`、`parseTyped`、`minify` 全套实现，扩展 [zray_bench](../skills/simd-json-benchmark/zray_bench/main.rx) 覆盖 `parse` + `stringify` + `minify` + `parseTyped`。
5. **`SJ-5`（全量一致性与不退化量化终审）**：
    - 运行 `python3 skills/simd-json-benchmark/scripts/run_bench.py --assert-no-regression`：需明确**“全过”不意味着 14 项必须全部超过纯 Zig 原生实现**，且必须**单独隔离测量**（先完成编译与 448 份一致性测试，待空闲后独立或逐项单独测 `zsimdjson` 与 `zray_bench`，避免与编译/测试/多任务混跑引入热节流或冷启动抖动而误判）——在从第一性原理充分挖掘 `genz`/编译器与算法优化空间、确认已无明显继续优化空间的前提下，允许纯 RX/ZX `zray std:json` 相对同机纯 Zig 参考实现 `zsimdjson` 保留 **≤ 6% 的性能误差**（即各项达到同机 `zsimdjson` 实测吞吐的 **≥ 94%** 即视作达标，不以高于同机 `zsimdjson` 94% 的硬编码绝对值卡死；严禁尚未充分优化就提前放水）；
    - 用 `zray_bench`（纯 RX/ZX 通过 `zxc build --mode app --optimize fast` 编译）在 Apple M6 上的参考底线如下（按同机 `zsimdjson` 实测的 ≥ 94% 口径同步核对）：
        - UTF-8 校验：`canada.json` / `gsoc-2018.json` ≥ `120.0 GB/s`、`twitter.json` ≥ `40.0 GB/s`
        - Stage 1 结构索引：`twitter.json` ≥ `11.0 GB/s`
        - 扁平 Tape DOM：`twitter.json` ≥ `5.2 GB/s`、`canada.json` ≥ `2.1 GB/s`、`gsoc-2018.json` ≥ `7.5 GB/s`
        - 按需与乱序结构体：`twitter_partial_ordered` ≥ `7.6 GB/s`，乱序 `twitter_partial_shuffled` ≥ `5.2 GB/s`（显著快于 C++ On-Demand 乱序重扫）
        - `JsonValue` 兼容树形：`twitter.json` ≥ `2.9 GB/s`、`canada.json` ≥ `1.3 GB/s`（较现行 `0.81 / 0.60 GB/s` 提升 ~3×）
        - `stringify`：`twitter.json` ≥ `2.8 GB/s`；`minify`：`twitter.json` ≥ `12.5 GB/s`、`canada.json` ≥ `26.0 GB/s`
    - 对接 `simdjson-data` 448 份文件测试集、原 `execution_test.zig`（含 OOM 零泄漏）与新增 `--mode app` 应用端到端测试 100% 通过；
    - `objdump -d` 核对无标量退化/栈溢出，`-fno-llvm` 标量回退与 `x86_64_v3` 交叉编译通过。
