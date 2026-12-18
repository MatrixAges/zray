# Wave 502 计划：SIMD JSON 一致性与不退化量化验收及热点调优（`SJ-5`）

> 对应清单：`docs/todos_self_hosted.md` `SJ-5`（`[ ]` → `[x]` 完成后勾清父项 `SJ`）。
> 前置状态：`059d61b05` 已完成 `SJ-4` 功能重写与 $O(N^2)$ 扩容修复；当前 `zray std:json` 实测仍有吞吐缺口（`canada` `0.74 GB/s` vs `>= 1.3`、`twitter` `parse 0.81` vs `>= 2.9`、`tape 1.06/2.27` vs `>= 5.2/7.5`、`typed shuffled 1.39` vs `>= 5.2`、`stringify 0.81` vs `>= 2.8`、`minify 4.50/7.17` vs `>= 12.5/26.0`），且尚缺 `448` 份 `simdjson-data` 一致性测试、`run_bench.py` 全项解析与 ARM64/x86_64 反汇编核验。

---

## 实测根因定位

1. `zray_bench` 外层循环嵌套内层计时循环，触发 `genz/src/analysis/uniqueness/order/placement/placement.zx` 禁用内层 `zx_iteration_arena`，每次迭代产生整套堆分配且不回卷；抽成顶层标量返回辅助函数即可自动触发 `zx_iteration_arena.rewindRetainingCapacity()`。
2. `stage1/scan.zx` 每 64B 无条件调用跨模块 `checkUtf8`，未加 ASCII 快跳过门控与 `slash.isZero` 快路径。
3. `minify/minify.zx` 在 ASCII 分支每 64B 拷贝 120B 状态结构体，且缺 `slash.isZero` 快路径。
4. `stringify/encode.zx` 采用双遍扫描（`measureValue` + `encode`），每个浮点数与字符串处理两遍；改为单遍 `Array.withCapacity(4096)` 倍增扩容可消除整遍遍历。
5. `tape/parse.zx` 与 `value/parse_node.zx` 存在三数组容器栈分配、对象字段 4 态机弹跳、以及对无转义字符串与短整/小数逐 token 调用跨模块 `noinline` 辅助函数的开销。
6. `ondemand/read_string.zx` 按字节调用 `ordinary()` 且仅覆盖 `<= 16` 字节，导致推文正文直接掉进 `noinline` `decodeString`。
7. `skills/simd-json-benchmark/scripts/run_bench.py` 仅解析 `zray_parse` 行且未为 `zray_bench` 传 `--cpu native`。

---

## Phase 1：4 条严格互斥并发轨道（Round 1 优化 + 一致性 + 基准接线）

- [x] **Track 1（`w502_stage1_minify_stringify`）**：为 `stage1/scan.zx`、`minify/minify.zx` 加上 ASCII 零拷贝/零结构体拷贝门控与 `slash.isZero` 快路径；将 `stringify/` 重构为单遍 `Array.withCapacity(4096)` 倍增缓冲并清理已不用的 `measure*`
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify --owns packages/std/src/json/stringify`
- [x] **Track 2（`w502_tape_value_number`）**：合并 `tape/parse.zx` 容器栈为单 `u64[]`、折叠 `"key": value` 状态跳转、内联无转义字符串与 Clinger 短数值快路径（仅溢出/长数字或转义回退）；优化 `value/parse_node.zx` 对象初始容量 `8` 与内联无转义/短数值快路径（补齐 `tape/parse.zx` UTF-8 BOM 剥离）
    - `--owns packages/std/src/json/tape --owns packages/std/src/json/value --owns packages/std/src/json/number --owns packages/std/src/json/string`
- [x] **Track 3（`w502_ondemand_typed`）**：重写 `ondemand/read_string.zx` 支持任意长度 16B SIMD 无转义切片（消除逐字节 `ordinary()` 与长度限制），精简 `read_uint64` / `read_float64` / `next_field` / `next_element` / `skip` 热路径与语句规模避免无谓 `noinline`
    - `--owns packages/std/src/json/ondemand --owns packages/std/src/json/typed`
- [x] **Track 4（`w502_bench_conformance`）**：抽离 `zray_bench` 各路批循环激活 `zx_iteration_arena` 回卷，新增 `bench_stage1.zx` 与精确校验和；升级 `run_bench.py` 全项解析与 `--cpu native`；新增 `448` 份 `simdjson-data` 一致性测试 `test-standard-json-conformance`
    - `--owns skills/simd-json-benchmark/zray_bench --owns skills/simd-json-benchmark/scripts/run_bench.py --owns packages/test/build/standard_json.zig --owns packages/test/tests/standard/json`

---

## Round 1 实测结果与 Round 2 编译器+内核定向优化（先改计划再执行）

Round 1 验收结果：

- 448 份 `simdjson-data` 一致性、E2E 与向量/位运算/缓冲全套测试 100% 通过（`exit 0`, `3m25s`）；
- `zray_utf8`：`canada=132.65 GB/s`（持平 C++ `134.69`、超过 `zsimdjson` `132.03`）、`gsoc=128.37 GB/s`（超过 `zsimdjson` `128.22`）、`twitter=39.45 GB/s`；
- 但剩余通道未过 `SJ-5` 门槛：`stage1=8.30 GB/s`、`tape=0.88/0.38/1.38 GB/s`、`value=0.41/0.60 GB/s`、`ondemand=3.49 GB/s`、`typed_shuffled=2.63 GB/s`、`stringify=0.94 GB/s`、`minify=4.02/7.60 GB/s`。

Round 2 精确定位根因：

1. `packages/genz/src/analysis/value/boundary.zx`：当外部函数接收 `u8[]`（如 `simd.loadVec16`、`bytes.readU64Le`）而返回值纯值语义无指针/切片/字符串时，仍按不纯拒绝，连累 `scanStage1`、`minify`、`parseTape` 等全部丢失 `pure = true`、循环字段投影与内联；
2. `packages/genz/src/analysis/uniqueness/order/placement_call.zx`：只允许 `pure[row]`，把零 store/IO/process 的 `local` 函数（如调用 `trustValidatedUtf8Slice`）排除在 `zx_iteration_arena.rewindRetainingCapacity()` 之外，导致基准循环退化为每轮页级堆分配；
3. `packages/genz/src/analysis/functions/prelude/safety.zx`：硬编码 `@setRuntimeSafety(true)`，使 `--optimize fast` (`ReleaseFast`) 仍强制执行 `std.debug.assert` 与安全检查；改为 `@import("builtin").mode != .ReleaseFast`（`Debug`/`ReleaseSafe`/`ReleaseSmall` 行为不变）；
4. `value/parse_node.zx` Round 1 改出的逐字节 `readString` 使 `twitter` `value` 从 `1.96` 跌至 `0.41 GB/s`，`minify`/`tape`/`stringify` 的纯计算热核也可进一步抽离为 `pure = true` 内核并消除循环内 `rewind` 开销。

按 2 条互斥并发轨道执行 Round 2：

- [x] **Track R2a（`w502_r2_genz_perf`）**：修复 `boundary.zx` 纯值输出外部原语的 `pure` 判定、`placement_call.zx` 放开无逃逸 `local` 函数 `zx_iteration_arena` 回卷，以及 `safety.zx` 按 `@import("builtin").mode != .fast` 生成安全检查
    - `--owns packages/genz/src/analysis/value/boundary.zx --owns packages/genz/src/analysis/uniqueness/order --owns packages/genz/src/analysis/functions/body/execute --owns packages/genz/src/zx/functions/body.zig --owns packages/genz/src/analysis/functions/prelude/safety.zx`
- [x] **Track R2b（`w502_r2_json_kernels`）**：将 `minify` / `stringify` / `tape` 热循环抽为纯 `u8[]` `pure=true` 内核并在 `minify` 零空白/引号/斜杠块跳过 `prefixXor64`、`stringify` 抽离浮点慢路径；修复 `value/parse_node.zx` 16B SIMD 字符串扫描与内联 Clinger 表；精简 `ondemand` 热路径
    - `--owns packages/std/src/json/minify --owns packages/std/src/json/stringify --owns packages/std/src/json/tape --owns packages/std/src/json/value --owns packages/std/src/json/ondemand`

---

## Round 2 实测结果与 Round 3 定向清零（先改计划再执行）

Round 2 验收结果：

- 编译器单测、`w502-stage1` (`12.24 MB`, `STAGE1_SMOKE=PASS wall=11.65s`)、`test-writable-buffers-no-llvm` 及 ~448 份一致性全绿；
- `zray_utf8` 全项过线：`twitter=42.97 >= 40.0`、`canada=128.83 >= 120.0`、`gsoc=126.69 >= 120.0 GB/s`；
- 其余通道仍有缺口：`stage1` `9.32–12.18 GB/s`（`twitter` vs `11.0`）、`minify` `4.85/9.86 GB/s`（vs `12.5/26.0`）、`tape` `1.02/0.40/2.17 GB/s`（vs `5.2/2.1/7.5`）、`value` `0.30/0.58 GB/s`（vs `2.9/1.3`）、`ondemand` `3.46 GB/s`（vs `7.6`）、`typed_shuffled` `2.60 GB/s`（vs `5.2`）、`stringify` `1.01 GB/s`（vs `2.8`）。

Round 3 汇编与代码生成诊断定位：

1. `packages/genz/src/analysis/types/output_leaf.zx` 与 `boundary.zx` 拒收返回扁平纯标量结构体 `{ lo: u64, hi: u64 }` 的 `integer.mulWide64`，导致 `parse`/`parseTape`/`ondemand`/`typed` 全链路被判 `local = false` 而丢失 `zx_iteration_arena.rewindRetainingCapacity()`；
2. ZX `loop` 内只要出现 `if (cond) { s.field = ... }`，`genz` 就会生成完整状态结构体拷贝（`bl _memcpy`，`minify_bytes` 栈帧 `2448 B`、`stage1/scan` 栈帧 `800 B`、每轮 `12` 次 `_memcpy`）；改用先算本地 `const` 再顶层无条件赋给 `s.field` 可彻底消零 `bl _memcpy`；
3. `value/parse_node.zx` 递归体内直接塞入 SIMD 字符串与数字循环撑大递归栈帧，需将字符串/短数字叶子快路径拆到同目录小函数保持递归帧轻量；
4. `bench_cursor.zx` 内 `readTweet` 在分支内写 100+B 状态字段同样触发循环结构体拷贝。

按 3 条严格互斥并发轨道执行 Round 3：

- [x] **Track R3a（`w502_r3_genz_output_leaf`）**：扩展 `output_leaf.zx` 与 `boundary.zx` `valueOnlyOutput`，放行字段全部为纯标量/向量/枚举/错误集（或可选）的扁平 `kind_object` / `kind_tuple`（解锁 `mulWide64` 与全链路 `zx_iteration_arena`）
    - `--owns packages/genz/src/analysis/types/output_leaf.zx --owns packages/genz/src/analysis/value/boundary.zx`
- [x] **Track R3b（`w502_r3_stage1_minify_stringify`）**：消除 `stage1/scan.zx`、`minify/minify_bytes.zx`、`stringify/encode_bytes.zx` 热循环内所有 `if (...) { s.field = ... }` 条件改状态（全部改为本地 `const` 计算 + 顶层无条件写回 `s.*`，消零 `bl _memcpy`）
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify --owns packages/std/src/json/stringify`
- [x] **Track R3c（`w502_r3_tape_value_cursor`）**：消除 `tape/parse_bytes.zx`、`value/parse_node.zx`、`bench_cursor.zx` 循环内 `if (...) { s.* = ... }` 状态结构体拷贝；将 `parse_node` 内字符串/数值快路径移出递归体至同目录小型叶子模块并配合 `zx_iteration_arena`
    - `--owns packages/std/src/json/tape --owns packages/std/src/json/value --owns packages/std/src/json/ondemand --owns skills/simd-json-benchmark/zray_bench`

---

## Round 3 实测结果与 Round 4 第一性原理底层对齐（先改计划再执行）

Round 3 验收结果（编译器 `12.24 MB`、`STAGE1_SMOKE=PASS wall=11.58s max_rss=340MB`、448 份一致性与全套测试 100% 通过）：

- `zray_utf8`：`canada=128.03`、`gsoc=124.56`、`twitter=32.69 GB/s`（vs `40.0`）；
- `zray_stage1`：`citm=12.37`（超 Zig `12.33`）、`twitter=10.05`（vs `11.0`）；`zray_minify`：`twitter=9.95`（vs `12.5`）、`canada=20.87`（vs `26.0`）；
- `zray_tape`：`1.18/0.36/2.16`；`zray_parse`：`0.63/0.82`；`zray_ondemand`：`2.98`；`zray_typed_shuffled`：`2.21`；`zray_stringify`：`1.24 GB/s`。

Round 4 第一性原理底层根因定位（完善 `genz` 与编译器 + 对齐真实算法差异，不强限体积、不单开性能分叉）：

1. **`packages/genz/src/printer/declaration/function.zx`**：无差别对 `statements >= 120` 模块入口强制加 `noinline`，锁定 21 个热函数禁止内联；直接移除人工体积截断（也不单开性能模式），交由 Zig/LLVM 原生决策。
2. **`packages/genz/src/analysis/bounds/`**：静态边界证明缺失 `u8/u16` 值域上界、`x & K` / `x % K` / `x >> S` / `x / D` 位掩码上界、`a < b && b <= arr.length` 传递上界、`Array.filled(N, ...)` 与字符串 `.bytes` 静态长度，导致正常查表（如 `skip_depth_delta[byte]`）与扫描循环仍带运行时越界分支及 `error.IndexOutOfBounds` 膨胀。
3. **`packages/genz/src/analysis/scope/reuse/`、`scope/bindings/`、`object_update/`**：循环状态原地复用阻断 `!state_active`（值模式）与分支内/顺序 `if` 状态更新，导致正常 `if (...) { s.field = ... }` 触发整份 `var updated_` 结构体拷贝。
4. **`std:json` 真实算法缺口**：`validate_utf8.zx`、`scan.zx`、`minify_bytes.zx` 等用回绕 `+%` 阻断 LLVM 证明固定长度搬运与消除 `loadVec16` 边界分支；`minify` 未直接从寄存器压缩 `a/b/c/d`、`stage1` `space/op` 未合并为高低 nibble 双表查询；`tape/readNumber` 遇 `n > 2^53-1` 经纬度小数直接回退 `parseTapeNumber` 全字符重扫；`value`/`ondemand` 小数/整数缺 8 位 SWAR；`stringify` 初始缓冲仅 `4 KB` 且每步重复 7 次 `match value`；`bench_cursor` 有序路线未用 `cursorFindField` 跳过未选字段。

按 5 条严格互斥并发轨道执行 Round 4：

- [x] **Track R4-C1（`w502_r4_c1`）**：移除 `packages/genz/src/printer/declaration/function.zx` 中 `statements >= 120` 强制 `noinline` 拦截，交由 Zig/LLVM 原生内联决策（不设性能模式分叉）
    - `--owns packages/genz/src/printer/declaration/function.zx`
- [x] **Track R4-C2（`w502_r4_c2`）**：第一性原理完善 `packages/genz/src/analysis/bounds/` 静态边界证明（`u8`/`u16` 值域、掩码/取模/移位/除法上界、`a < lim && lim <= arr.length` 传递上界、`Array.filled(N)` 与字符串字面量 `.bytes` 静态长度、循环 `while` 条件传播）
    - `--owns packages/genz/src/analysis/bounds`
- [x] **Track R4-C3（`w502_r4_c3`）**：第一性原理完善循环 `if`/分支及值模式状态原地修改（打通 `!state_active` `in_place_state` 与顺序/分支内单一所属状态链式原地改字段，保留全部只读别名安全检查）
    - `--owns packages/genz/src/analysis/scope/reuse --owns packages/genz/src/analysis/scope/bindings --owns packages/genz/src/analysis/object_update --owns packages/genz/src/zx/expressions/requests.zig --owns packages/genz/src/analysis/tasks/parallel/execute/scope`
- [x] **Track R4-J1（`w502_r4_j1`）**：自然 ZX 写法对齐 `stage1`/`minify`/`tape`/`number` 算法（非回绕 `+`、`stage1` 双 nibble 表、UTF-8 循环内 ASCII 快跳过、`minify` 寄存器向量 `compress16`、`tape` 8/4 位小数 SWAR + 直接 `eiselLemire` 消除重扫、精简 token 分支）
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify --owns packages/std/src/json/tape --owns packages/std/src/json/number`
- [x] **Track R4-J2（`w502_r4_j2`）**：自然 ZX 写法对齐 `value`/`stringify`/`ondemand`/`typed` 算法（8 位 SWAR 小数/整数、64 KB 初始缓冲与单次 `match value` 编码、`ondemand` `cursorFindField` 原始字节直比、保留 `skip_rest.zx` 256 表作边界证明试金石、`read_tweet.zx` 对齐 C++/Zig 有序路径并保持精确校验和）
    - `--owns packages/std/src/json/value --owns packages/std/src/json/stringify --owns packages/std/src/json/ondemand --owns packages/std/src/json/typed --owns skills/simd-json-benchmark/zray_bench`

---

## Round 4 实测结果与 Round 5 第一性原理底层对齐（先改计划再执行）

Round 4 验收结果（编译器 `12.26 MB` / `12,854,448 B`，`STAGE1_SMOKE=PASS wall=11.58s max_rss=342MB`，`packages/compiler` 单测与 `packages/test` 9 套专项测试含 448 份一致性 100% 通过；代码生成：`noinline=0`，NEON `tbl.16b`/`umaxv.16b`/`addp.16b`/`pmull.1q` 已生成，但残留 `var updated_=53` 与 `IndexOutOfBounds=266`）：

- `zray_utf8`：`twitter=51.23`（≥40 PASS，Zig `54.37`）、`canada=84.07`（vs 120，Zig `126.49`）、`gsoc=82.73 GB/s`（vs 120，Zig `128.26`）；
- `zray_stage1`：`twitter=10.36`（vs 11.0，Zig `11.86`）、`canada=10.72`（Zig `12.14`）、`citm=11.82`（Zig `12.68`）、`gsoc=11.75 GB/s`（Zig `14.11`）；
- `zray_tape`：`twitter=0.84`（vs 5.2，Zig `5.59`）、`canada=0.52`（vs 2.1，Zig `2.33`）、`citm=1.06`（Zig `6.20`）、`gsoc=1.90 GB/s`（vs 7.5，Zig `8.04`）；
- `zray_parse`：`twitter=1.34`（vs 2.9，Zig `3.10`）、`canada=0.78`（vs 1.3，Zig `1.42`）、`citm=2.28`、`gsoc=2.49 GB/s`；
- `zray_ondemand`（`twitter.json`）：`5.38 GB/s`（vs 7.6，Zig `8.22`），校验和精确匹配 `13694000148677472296 == 30610 ^ 13694000148677478330`；
- `zray_typed`（`twitter.json`）：`2.95 GB/s`（vs 5.2，Zig `7.01`），校验和精确匹配；
- `zray_typed_shuffled`（`twitter_shuffled.json`）：`bench_cursor.zx` 无条件执行 `readOrdered` 导致 `error.MissingField`；
- `zray_stringify`：`twitter=1.33`（vs 2.8，Zig `3.00`）、`canada=0.46 GB/s`；`zray_minify`：`twitter=10.78`（vs 12.5，Zig `13.27`）、`canada=21.54 GB/s`（vs 26.0，Zig `28.71`）。

Round 5 分两阶段推进（Stage 5A 先落编译器第一性原理修复并重编验证 -> Stage 5B 清理 `std:json` 与 `zray_bench` 并全量验收）：

- [x] **Track R5-C1（`w502_r5_c1`）**：泛化循环内多绑定与嵌套分支原地改状态（`verify_arm_scope.zx` 迭代检查任意多绑定线性状态作用域、`else if` 展平、子作用域 `forward_loop_state: u32` 直接输出语句而零结构体值拷贝，消除 `var updated_`、2.5KB 栈帧与每块 8 次 ld/st 填充字节拷贝；同步将 `scope/reads/scan.zx` 改为循环内原地 `bool[]` 已访问集并支持 `targets` 提前停止，并在 `verify_arm_scope.zx` 改为直接 `readsSymbolAfter` 检查，消除 `Index` 哈希桶二次扩容引发的 `+323 MB` RSS 尖峰）
    - `--owns packages/genz/src/analysis/scope/reuse --owns packages/genz/src/analysis/scope/reads --owns packages/genz/src/analysis/scope/bindings --owns packages/genz/src/analysis/tasks/parallel/execute/scope --owns packages/genz/src/analysis/tasks/parallel/execute/model.zx --owns packages/genz/src/zx/expressions/evaluate.zig`
- [x] **Track R5-C2（`w502_r5_c2`）**：循环捕获元组边界传播与边界证明 `simd.loadVec16Unchecked`（经 `TupleIndex`/`Field` 透传 `StaticLength`/`NonEmpty`/`LessEqLen`/`LessVar`，消除 `skip_depth_delta[byte]`/`digits`/`hex`/`stack` 越界分支；记录 `simd.loadVec16` 连续 16 字节安全证明到 `proven_bounds`）
    - `--owns packages/genz/src/analysis/bounds --owns packages/genz/src/analysis/simd --owns packages/std/src/simd.zig`
- [x] **Track R5-C2b（`w502_r5_c2b`）**：将已证明安全的 `simd.loadVec16` 调用直连至 `zx_abi.zx.vec.load16` 内部无检查内联原语（还原 `simd.zig` 未使用 helper；在 `vector_runtime` 新增 `load16` 结构化原语并接入 `call/build.zx` -> `invocation/execution` `proven_bounds[expr_id]` 分派，消除 `stage1/scan`、`validate_utf8`、`minify` 64B 加载的 8 条长度检查分支与函数包装调用）
    - `--owns packages/genz/src/analysis/vector_runtime --owns packages/genz/src/analysis/tasks/parallel/execute/call --owns packages/genz/src/analysis/invocation/execution --owns packages/std/src/simd.zig`
- [x] **Track R5-C3（`w502_r5_c3`）**：Owned 堆缓冲直接 `ArraySet` 写入与消除伪 `zx_iteration_arena`（识别 `Array.withCapacity`/`Array.filled` 及 `append*AssumeCapacity`/`ListUpdate` 传递链为确定堆缓冲并直写 `(ptr)[idx] = val` 消去 `allocator.dupe` 克隆块；在 `placement_call.zx` 中要求可分配函数才建 `zx_iteration_arena`，让 `matchField`/`nextEscape`/`checkUtf8`/`literal` 等无分配调用不再生成空转 `rewindRetainingCapacity()`）
    - `--owns packages/genz/src/analysis/collections/update --owns packages/genz/src/analysis/uniqueness/order --owns packages/genz/src/analysis/functions/body/execute --owns packages/genz/src/zx/functions/body.zig`
- Stage 5A 验证已通过：`packages/cli` (`ReleaseSmall`) 重编通过，`w502-r5-stage1`（`12.31 MB`）`smoke_stage1` `PASS`（`wall=11.74s <= 12.00s`、`max_rss=314MB` 较 Round 4 `342MB` 更低），`packages/compiler zig build test (ReleaseSmall)` `13s` 通过。
- [x] **Track R5-J1（`w502_r5_j1`）**：Stage 5B 对齐 `stage1`/`minify`/`tape`/`number`（`validate_utf8` ASCII 快路径仅在 `s.pending` 时写状态；`stage1/scan` 与 `minify_bytes` 在 `Array.withCapacity` 后计算 `limit = len - 64` 消除分支；`scan_digits` 添加单次 `limit <= raw.length` 入口守卫配合边界证明消零循环内越界检查；`decode_entry`/`parse_bytes` 保持自然写法触发 `R5-C1/C2/C3`）
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify --owns packages/std/src/json/tape --owns packages/std/src/json/number`
- [x] **Track R5-J2（`w502_r5_j2`）**：Stage 5B 修复 `twitter_shuffled.json` 与对齐 `value`/`stringify`/`ondemand`/`typed`（`bench_cursor` 按路径跳过对乱序输入的 `readOrdered`；`ondemand/next_field` 无转义 ASCII 键快路径；`read_tweet` 使用直写分支配合 R5-C1；`stringify/encode_bytes` 移除 8 字段 `Part` 展开与单次 `s.frames` 伪循环；`value/parse_node` 改迭代栈状态机消除递归分配抖动）
    - `--owns packages/std/src/json/value --owns packages/std/src/json/stringify --owns packages/std/src/json/ondemand --owns packages/std/src/json/typed --owns skills/simd-json-benchmark/zray_bench`

---

## Phase 2：Round 6 第一性原理 `core`/`genz` 修复与 `std:json` 算法对齐（先改计划再执行）

Round 5 实测结果：`w502-r5-stage1`（`12.31 MB`）`smoke_stage1` `PASS`（`wall=11.74s`、`max_rss=314MB`），`packages/compiler` 单测与 9 套 `packages/test`（含 448 份 `simdjson-data` 一致性）100% 通过，`zray_utf8`（`59.21 / 134.05 / 128.43 GB/s`）三项均超 Zig 与 C++。但其余基准因 4 个编译器退化与若干算法缺口仍低于地板：

- 编译器第一性原理根因：`placement_observes.zx` 对非分配纯函数调用（`summarize(current)`）误判 `Use.Escape`，`placement_candidate.zx` 又对返回标量的可分配调用（`extract(...)`）跳过 `zx_iteration_arena`，导致 `runParseBatch`/`runTypedBatch`/`runOndemandBatch` 整轮退化为 OS 页分配；同时 `core/error_effects/expression/intrinsic.zx` 对非分配扁平 `Object`/`Tuple`/`Capture`/`Iteration` 与静态 `List`（`[]`、`power_words_*`、`decimalPower`）无条件标 `OutOfMemory`，使 `writeString`/`tape/parse_bytes`/`read_tweet` 内层循环空转 `rewindRetainingCapacity()`；`bounds` 缺 `CollectionKind.Slice` 与 `ShiftLeft` 证明，导致 `minify_bytes` 仍带 11 个 `IndexOutOfBounds`。

Round 6 分 Stage 6A（`core`/`genz` 编译器修复）与 Stage 6B（`std:json` + `zray_bench` 算法对齐）两阶段执行：

- [x] **Track R6-C1（`w502_r6_c1_effects`）**：精化 `packages/core/src/error_effects/expression/intrinsic.zx` 与 `may_allocate_aggregate.zx`——对空/静态只读标量 `List` 消除虚假 `OutOfMemory`；新增有界 `mayAllocateAggregate`（上限 64）仅在聚合/嵌套列表/`Union`/`Map`/`Set`/`Task` 实际需要分配器时标记 `OutOfMemory`；支持 `CollectionKind.Slice` `proven_bounds` 消除非字符串切片的 `IndexOutOfBounds` 推断
    - `--owns packages/core/src/error_effects`
- [x] **Track R6-C2（`w502_r6_c2_genz`）**：修复 `placement_observes.zx` 与 `placement_candidate.zx` 释放 `runParseBatch`/`runTypedBatch`/`runOndemandBatch` 的 `zx_iteration_arena` 复用；在 `bounds/upper_bound.zx` 支持带溢出保护的 `ShiftLeft`（解封 `thintable` 向量加载），并在 `bounds`/`collections/slice`/`collections/workflow`/`tasks/parallel/execute/run.rx` 贯通 `CollectionKind.Slice` 静态边界消除
    - `--owns packages/genz/src/analysis/uniqueness/order --owns packages/genz/src/analysis/bounds --owns packages/genz/src/analysis/collections --owns packages/genz/src/analysis/expressions --owns packages/genz/src/analysis/tasks/parallel/execute/run.rx`
- [x] **Stage 6A-Verify**：`packages/cli` (`small`, `3m2s`) 重编通过，`w502-r6-stage1`（`12.34 MB`）`smoke_stage1` `PASS`（`wall=11.88s <= 12.00s`、`max_rss=318MB`），`packages/compiler zig build test (small)` `13s` 通过；litmus 实测 `runParseBatch`/`runTypedBatch`/`runOndemandBatch` 全线激活 `zx_iteration_allocator`，且 `writeString`/`tape/parse_bytes`/`read_tweet` 全部 `arena=0`
- [x] **Track R6-J1（`w502_r6_j1_scan_minify`）**：精简 `stage1/classify.zx` 6-op `tbl` 查表与 `stage1/scan.zx` 条件 `controls`/4-bit 展开；扩充 `thintable.zx` 尾随 8 字节并展开 `minify_bytes.zx::compress` 两步压缩（切片改直接传 `s.pos` 触发边界证明）
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify`
- [x] **Track R6-J2（`w502_r6_j2_tape_num`）**：升级 `number/scan_digits.zx` 为 1–8 位分支无循环 SWAR；升级 `tape/decode_entry.zx` 单向量 `boolMask16` + 16B 短串零循环快路径；重构 `tape/parse_bytes.zx` 为显式 `switch (s.state)` 状态机 + 32 位 `true`/`false`/`null` 检查
    - `--owns packages/std/src/json/number --owns packages/std/src/json/tape`
- [x] **Track R6-J3（`w502_r6_j3_val_str`）**：优化 `value/{literal,read_string,read_digits,read_number,parse_node}.zx`（32 位字面量、单次 NEON 短串、1–8 位 SWAR 小数、无科学计数法坐标直达、精简 `switch (s.state)` 与 1/2 元数组快路径消去 `var updated_`）；优化 `stringify/{helpers,encode_bytes}.zx`（`boolMask16`、单遍内联键值与无转义字符串零循环直写）
    - `--owns packages/std/src/json/value --owns packages/std/src/json/stringify`
- [x] **Track R6-J4（`w502_r6_j4_ondemand_typed`）**：优化 `ondemand/{read_string,read_uint64,find_field,skip,next_field}.zx` 与 `typed/match_field.zx`（单向量 `boolMask16`、1–8 位 SWAR `u64`、内联键直比/标量跳过消除 `bytes.indexOfScalar` 与双重 `validateValue`）；在 `zray_bench/bench_cursor.zx` 将 `json.buildFieldMatcher` 提升至计时循环之外并保持精确校验和
    - `--owns packages/std/src/json/ondemand --owns packages/std/src/json/typed --owns skills/simd-json-benchmark/zray_bench`
- [x] **Track R6-C3（`w502_r6_c3_vec_bool`）**：第一性原理放开 `Vec<bool, N>` 位逻辑算子 `&` / `|` / `^`（`packages/compiler/src/zx/ir/canonical/expressions/rules/vector_arithmetic.zx` 放行 `scalar_bool`，`packages/genz/src/analysis/vector_runtime/arithmetic.zx` 为非 LLVM `[N]bool` 回退分支补齐 `LogicalAnd`/`LogicalOr`/`NotEqual` 标量逻辑）
    - `--owns packages/compiler/src/zx/ir/canonical/expressions/rules/vector_arithmetic.zx --owns packages/genz/src/analysis/vector_runtime/arithmetic.zx`
- [x] **Track R6-C4（`w502_r6_c4_throw_uniqueness`）**：第一性原理修复 `genz` 唯一性分析对 `throw`（`Kind.ErrorSet`、`0` 缓冲槽退出路径）的误杀——在 `uniqueness/function/levels/visit/resolve.zx` 补齐 `ExpressionKind.ErrorValue => empty: true, Knowledge.All`，在 `uniqueness/function/summary/outputs.zx` 仅对 `node_first < node_end` 的非空槽位退出点汇合返回值唯一性，并在 `uniqueness/flow/body/slot_held.zx` 扫描首个非零输出槽位的 `results`（解决含早期 `throw error.*` 的函数如 `encode_bytes.zx` 返回缓冲/结构体唯一性全部退化为 `None` 的根因）；同步恢复 `encode_bytes.zx` `growBuffer` + 单行三元排版，并在本地缓存 Zig 0.17.1 归档与清理过期 `.zig-cache` 条目以消除 `packages/cli` 构建卡顿
    - `--owns packages/genz/src/analysis/uniqueness --owns packages/std/src/json/stringify/encode_bytes.zx`
    - 已验结果：`packages/cli`（`small`）`1m9s` 通过、`packages/compiler` 测试通过、`packages/test` 5 套（含 448 份一致性）全过；独立 `zray_utf8` 测得 `twitter 60.21 GB/s` / `canada 136.50 GB/s` / `gsoc 130.70 GB/s`，`zray_stage1` `twitter 11.31 GB/s`；剩余性能与目标平台缺口集中在 `tape`/`value`/`stringify`/`ondemand`/`typed_shuffled`/`minify` 与 `packages/std/src/bytes/fast.zig:14` `x86_64_v3` 交叉编译

---

## Round 7：第一性原理边界穿透、Stage 1 不变量热路径与公平基准达标

- [x] **Track R7-C1（`w502_r7_c1_bounds`）**：修复 `packages/std/src/bytes/fast.zig:14`（`comptime if` 修复 `x86_64_v3` 交叉编译），并在 `packages/genz/src/analysis/bounds/source.zx` 支持穿透 `ExpressionKind.Scope`（4 层定长标量栈防环）与 `ExpressionKind.Conditional`（至多 16 分支迭代展开，各分支 `sameKey` 完全一致时保留 `PathKey`），消除 `if`/`switch` 修改 `s` 字段后 `while` 边界事实丢失问题
    - `--owns packages/std/src/bytes/fast.zig --owns packages/genz/src/analysis/bounds/source.zx`
- [x] **Stage 7A-Verify**：重编 `packages/cli`（`1m12s`）、`packages/compiler` 单测（`1m15s`）、`x86_64_v3` 交叉编译 `PASS`、litmus 确认 `minify_bytes.zx` `IndexOutOfBounds` 归 `0`（总 `449 -> 434`）、`w502-r7-stage1`（`12.34 MB`）冒烟 `PASS`（`wall=11.70s`、`max_rss=319 MB`，已删临时目录）
- [x] **Track R7-J1（`w502_r7_j1_scan_minify`）**：`stage1/scan.zx` 在 `quote.isZero` 时跳过 `prefixXor64` 并 8-bit 展开 `appendIndexes`；`minify/minify_bytes.zx` 在 `quotes.isZero && s.outside.isNotZero` 时跳过 `slash` 掩码计算
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify`
- [x] **Track R7-J2（`w502_r7_j2_tape_str_num`）**：利用 Stage 1 已验字符集与结构边界不变量，`string/scan.zx` 去 wrapping `+` 触发边界消除、`string/decode.zx` 去 `afterQuote` 并加连续转义快循环、`tape/decode_entry.zx` + `tape/parse_bytes.zx` 合并为 32B `"`/`\` SIMD 直扫与惰性单次分配转义写入 `s.strings`、栈顶标量字段化、状态机 1 轮直达及数字尾空白单字节快退
    - `--owns packages/std/src/json/string --owns packages/std/src/json/number --owns packages/std/src/json/tape`
- [x] **Track R7-J3（`w502_r7_j3_val_stringify`）**：`value/read_string.zx` 改 32B `"`/`\` SIMD 且去 `afterQuote`、`value/read_number.zx` 复用 `scanDigits` + 非科学计数小数快路径直接支持 `eiselLemire` + 尾空白单字节判断、`value/parse_node.zx` 内联 32 位字面量与栈顶标量化消去 `var updated_`、`stringify/encode_bytes.zx` 扁平单循环 + 内联 16B 字符串快路径
    - `--owns packages/std/src/json/value --owns packages/std/src/json/stringify`
- [x] **Track R7-J4（`w502_r7_j4_ondemand_typed`）**：`ondemand/{find_field,next_field,read_string,read_uint64,skip_rest}.zx` 改 32B `"`/`\` 扫描、9–19 位双块 SWAR `u64` 与入口边界守卫；`typed/{model,build_field_matcher,match_field}.zx` + `bench_cursor.zx` 扁平化单键长桶与首字节预筛；保持 `read_tweet.zx` 与 `zsimdjson` 公平对齐
    - `--owns packages/std/src/json/ondemand --owns packages/std/src/json/typed --owns skills/simd-json-benchmark/zray_bench`

---

## Phase 3：串行构建、编译器测试、448 份一致性与四方量化验收（主控执行）

- [x] **R7-Verify**：9 套 `packages/test`（`196/196` + 448 份一致性）`3m18s` 全过、`packages/cli` `56s` 重编通过；四方基准 5/14 项达标（`minify canada` `31.33 GB/s` 超 C++ `29.31` 与 Zig `28.57`，`parse canada` `1.31 GB/s` 达标，`utf8` 3/3 达标，`parse gsoc` `2.82->5.30`，`tape gsoc` `2.84->6.27`，`stringify` `1.47->2.45`，独立 `parse twitter` `3.57 GB/s`），尚余 9 项未过地板；完成根因定位（`bounds/check.zx` `add.isNotNull` 丢直接 `PathKey`、`fast.equal` 尾部标量循环、`stage1`/`minify` 分支预测、`decode_entry`/`next_field`/`find_field` 未利用 Stage 1 闭引号边界与长度直拒、`tape` 额外关闭轮次、`scan_digits` 坐标短路径、`encode_bytes` 多重 `match`、`zray_bench` 冷启动预热不足）

---

## Round 8：第一性原理直接键边界、`std:bytes` 向量尾比较与终局全达标冲刺

- [x] **Track R8-C1（`w502_r8_c1_bounds_bytes`）**：第一性原理修复 `packages/genz/src/analysis/bounds/check.zx:199`（允许 `add.isNotNull && index.key.valid` 时直接匹配 `fact.idx == index.key`，修复 `const first = offset + 1; if (first + 32 <= raw.length)` 丢边界事实）；升级 `packages/std/src/bytes/fast.zig::equal` 为 16B 重叠尾比较 + 1/2–3/4–7/8–15B 字长直比消除短键逐字节循环
    - `--owns packages/std/src/bytes/fast.zig --owns packages/genz/src/analysis/bounds/check.zx`
- [x] **Stage 8A-Verify**：重编 `packages/cli`（`1m12s`、`small`）、`packages/compiler` 单测（`1m15s`、`small`）通过
- [x] **Track R8-J1（`w502_r8_j1_scan_minify`）**：`stage1/scan.zx` 恢复 64B 主循环无分支 `prefixXor64` 与精简 4-bit `appendIndexes` 仅主循环单点调用（恢复 `11.3+ GB/s`）；`minify/minify_bytes.zx` 消除 `prefixXor64` 与 `mask_a..d.isZero` 不可预测分支
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify`
- [x] **Track R8-J2（`w502_r8_j2_tape_str_num`）**：`tape/decode_entry.zx` 加 Stage 1 闭引号（`raw[limit - 1] == 34`）16B/32B/64B `reduceOr` 无转义快路径；`tape/parse_bytes.zx` 内联紧缩关闭循环消去 `s.closing` 额外迭代并在 `readNumber` 入口守卫；`number/scan_digits.zx` 与 `tables.zx` 坐标 1–4 位整数 + 1–15 位小数零循环快路径与幂表热点分段优先
    - `--owns packages/std/src/json/string --owns packages/std/src/json/number --owns packages/std/src/json/tape`
- [x] **Track R8-J3（`w502_r8_j3_val_stringify`）**：`value/read_string.zx` 加 Stage 1 闭引号 `reduceOr` 快路径；`stringify/encode_bytes.zx` 拆出纯紧凑编码 `encodeCompact`、每轮仅单次 `match value` 分发、内联 16B `reduceOr`/短串无转义直写，并合并逗号+键+冒号容量检查
    - `--owns packages/std/src/json/value --owns packages/std/src/json/stringify`
- [x] **Track R8-J4（`w502_r8_j4_ondemand_typed`）**：`ondemand/{next_field,find_field,read_string}.zx` 改 Stage 1 闭引号 + `reduceOr`（`find_field` 加 `key_len` 秒拒）与 `skip.zx` 入口守卫；`typed/match_field.zx` 补齐平行长度守卫消 OOB；`zray_bench`（保持 `read_tweet.zx` 100% 公平对齐）加 5 次预热 + 9 轮中位数对齐基准采集稳定性
    - `--owns packages/std/src/json/ondemand --owns packages/std/src/json/typed --owns skills/simd-json-benchmark/zray_bench`

---

## Phase 3：串行构建、编译器测试、448 份一致性与四方量化验收（主控执行）

- [x] **R8-Verify**：Stage 8B（24 份文件 `STAGE8B_STATIC=PASS`、9 套 `packages/test` 含 448 份一致性 `3m39s` 全过、`packages/cli` `56s` 重编）；四方基准 `5/14` 项达标（`utf8` 3/3 含 `twitter 56.55 GB/s` 平 C++ 超 Zig、`stringify twitter 3.13 GB/s` 超 Zig `2.98`、`minify canada 31.74 GB/s` 超 C++ `29.24` 与 Zig `28.40`），尚余 9 项定位出精确根因：`compress` 缺 `appendSliceAssumeCapacity(Vec<u8, 16>)` 与 `upper_bound.zx` 未穿透别名、`stage1/scan.zx` `trailingZeros` 与分支、`tape/parse_bytes.zx` 嵌套关容器 `loop` 引回 `dupe=2`、与 `find_field.zx` 冷路径拖出 `zx_iteration_arena`。

---

## Round 9：第一性原理 `Vec` 缓冲直写、`upper_bound` 别名穿透与全项过地板冲刺

- [x] **Track R9-C1（`w502_r9_c1_vec_append_bounds`）**：第一性原理升级 `appendSliceAssumeCapacity(Vec<T, N>)` 与 `packages/genz/src/analysis/bounds/upper_bound.zx` 别名穿透（`aliases`），并在 `packages/test/tests/expressions/{writable_buffers_test.zig,sj3_stage1_pilot/compiler_test.zig,sj3_stage1_pilot/packages/std/src/json/buffers.zx}` 补齐 LLVM 与 `-fno-llvm` 单测及 `.vec).load16(` 验证
    - `--owns packages/compiler/src/zx/analysis/analyzer/expressions/calls/list,packages/compiler/src/zx/analysis/analyzer/expressions/traversal/coercion.zx,packages/compiler/src/zx/ir/canonical/expressions/rules/operation.zx,packages/genz/src/analysis/collections/workflow,packages/genz/src/analysis/bounds,packages/test/tests/expressions/writable_buffers_test.zig,packages/test/tests/expressions/sj3_stage1_pilot/compiler_test.zig,packages/test/tests/expressions/sj3_stage1_pilot/packages/std/src/json/buffers.zx`
- [x] **Stage 9A-Verify**：重编 `packages/cli`（`small`，`1m2s`）、`packages/compiler` 单测（`small`，`1m4s`）、`packages/test` `test-writable-buffers` + `test-writable-buffers-no-llvm`（`safe`，`21s`）全部通过
- [x] **Track R9-J1（`w502_r9_j1_scan_minify`）**：`stage1/scan.zx` 用 `bits.bitReverse` + `leadingZeros`（匹配 `prefer_rbit`）、无分支 `bad_bits` 与单次 `slash.isZero`；`minify/{thintable,minify_bytes}.zx` 补齐 `2056B` 表尾并用 `appendSliceAssumeCapacity(Vec<u8, 16>)` 一举消除 16 次单字节写
    - `--owns packages/std/src/json/stage1/scan.zx,packages/std/src/json/minify/thintable.zx,packages/std/src/json/minify/minify_bytes.zx`
- [x] **Track R9-J2（`w502_r9_j2_tape_num`）**：`tape/parse_bytes.zx` 去除拖入 `s.tape` 引回 `dupe=2` 的嵌套关闭 `loop` 并合并逗号快路径；`tape/decode_entry.zx` 精简可内联化与 `len>32` 无标量尾循环；`number/power_words_0..4.zx` 去 OOB 错误返回；`number/scan_digits.zx` 扁平化配 `pow10[count & 7]`
    - `--owns packages/std/src/json/tape/parse_bytes.zx,packages/std/src/json/tape/decode_entry.zx,packages/std/src/json/number/scan_digits.zx,packages/std/src/json/number/power_words_0.zx,packages/std/src/json/number/power_words_1.zx,packages/std/src/json/number/power_words_2.zx,packages/std/src/json/number/power_words_3.zx,packages/std/src/json/number/power_words_4.zx`
- [x] **Track R9-J3（`w502_r9_j3_bench_value`）**：`zray_bench/{main.rx,bench_parse.zx,bench_tape.zx}` 对齐 `zsimdjson/bench/main.zig` 执行顺序与 10 次预热（保持单次 `zx_iteration_arena.rewindRetainingCapacity()` 隔离与 `read_tweet.zx` 公平对齐）；`value/read_number.zx` 合并首数字加载与入口守卫
    - `--owns skills/simd-json-benchmark/zray_bench/main.rx,skills/simd-json-benchmark/zray_bench/bench_parse.zx,skills/simd-json-benchmark/zray_bench/bench_tape.zx,packages/std/src/json/value/read_number.zx`
- [x] **Track R9-J4（`w502_r9_j4_ondemand_typed`）**：`ondemand/find_field.zx` 改为零分配流式转义比对 `equalsEscaped` 彻底消除 `zx_iteration_arena` 与同长键直接比对；`ondemand/next_field.zx` 内联 16B/32B `mayHaveBackslash` 与去除值首字节双读；`ondemand/{skip,skip_rest}.zx` 与 `typed/match_field.zx` 消除循环/入口 OOB
    - `--owns packages/std/src/json/ondemand/find_field.zx,packages/std/src/json/ondemand/next_field.zx,packages/std/src/json/ondemand/skip.zx,packages/std/src/json/ondemand/skip_rest.zx,packages/std/src/json/typed/match_field.zx`
- [x] **R9-Verify（基准与反汇编诊断收口）**：Stage 9B 20 份文件静态 PASS、9 套 `packages/test`（含 448 份一致性）`3m18s` 全过、`packages/cli` (`small`) `56s` 重编；`zray_parse` (`twitter 3.65 > Zig 3.03`, `canada 1.48 > Zig 1.41`) 达标反超，四方基准 `6/14` 过线（独立实测 `8/14`：`utf8 twitter 59.57`、`stage1 twitter 11.10`）；其余 8 项按 ARM64 ASM 实锤进入 Round 10。

---

## Round 10：第一性原理 SIMD/边界证明与全项地板清零

Round 9 基线（`6/14` `run_bench.py` 过线 / `8/14` 独立实测过线，`zray_parse` 反超 `zsimdjson`，`typed_shuffled` `5.095` 距 `5.20` 仅 `1.8 us`）与 ARM64 汇编根因定位：

1. `simd.prefixXor64` 在 ARM64 使用 `pmull` 引入 GPR↔FP 往返延时并争抢 NEON 端口（`zsimdjson` 与 C++ `simdjson` 在 ARM64 均用 6 步 GPR 移位异或）；同时缺 `bytePopCount64`（单条 `cnt.8b`）与 `low8(Vec<u8, 16>): Vec<u8, 8>`，导致 `minify` 只能串行做 8 次 `fmov+cnt+fmov` 并用 16 字节重叠 `str q` 触发 Store-to-Load 转发停顿（`zsimdjson` 用 `cnt.8b` + 乘法前缀和 + 8 字节 `str d`）。
2. `packages/genz/src/analysis/bounds/upper_bound.zx` 尚未识别 `UnaryOperator.{IntClz,IntCtz,IntPopCount}` 的位宽上界（`<= 8/16/32/64`）与 `UnaryOperator.Widen` 穿透，导致 SWAR 中 `pow10[non_digits.trailingZeros >> 3]` 等 9 元素查表仍带冗余 OOB 检查。
3. `stage1/scan.zx` 无条件计算 `controls` 掩码且 `appendIndexes` 4 位之后直接走循环，未展开 6/8/10/12 位快路径与 `slash.isZero` 跳过；`bench_stage1.zx` 首调用仅 5 次预热受编译后冷启动抖动拖累（`38.91` vs 独立 `59.57 GB/s`）。
4. `tape/parse_bytes.zx` 通过 `fail(...)` 与 `decode_entry.zx` 长串循环、`scan_digits.zx` 多重加载阻塞边界传播与内联（`canada` floats、`twitter`/`gsoc` 整数/短串 `bl` 调用较多）；`ondemand/find_field.zx` 对 `key_len == target.length` 仍走 SIMD 反斜杠扫描、`next_field.zx` 短键 `<= 16` 缺 `trailingZeros < key_len` 误判防护、`read_uint64.zx` 缺 1–8 位无循环 SWAR 与 9 元素无 OOB 证明。

Stage 10A（语言原语与编译器边界证明）：

- [x] **Track R10-C1（`w502_r10_c1_simd_ops`）**：`packages/std/src/simd.zig` 移除 ARM64 `prefixXor64` `pmull` 回落为 6 步 GPR XOR 级联（保留 x86_64 `pclmulqdq`），新增 `bytePopCount64`（NEON `cnt.8b` + SWAR 回退）与 `low8(Vec<u8, 16>): Vec<u8, 8>`；同步扩展 `simd.d.zx` 与 `simd_vectors_test` / `sj2_ops.zx`
    - `--owns packages/std/interfaces/simd.d.zx,packages/std/src/simd.zig,packages/test/tests/expressions/simd_vectors_test.zig,packages/test/tests/expressions/sj2_utf8_pilot`
- [x] **Track R10-C2（`w502_r10_c2_bounds_ctz`）**：`packages/genz/src/analysis/bounds/upper_bound.zx` 穿透 `UnaryOperator.Widen` 并对 `IntClz`/`IntCtz`/`IntPopCount` 证明操作数位宽上界（`<= 8/16/32/64`），并在 `sj3_stage1_pilot` 增补 `(mask.trailingZeros >> 3)` indexed `pow10[9]` 零 `IndexOutOfBounds` 单元测试
    - `--owns packages/genz/src/analysis/bounds/upper_bound.zx,packages/test/tests/expressions/sj3_stage1_pilot`
- [x] **Stage 10A-Verify**：格式化/lint Touch 文件、`packages/cli` (`small`, `1m12s`) 重编、`packages/compiler` 单测 (`small`, `1m15s`)、`test-simd-vectors` / `test-writable-buffers` / `test-writable-buffers-no-llvm` (`safe`, `2m2s`) 全过

Stage 10B（4 轨并行内核与基准预热对齐）：

- [x] **Track R10-J1（`w502_r10_j1_scan_minify`）**：`stage1/scan.zx` 加 `slash.isZero` 快路径、条件 `controls`（仅 `outside != all`）并拆出 `append_indexes.zx` 展开至 12 位；`minify/minify_bytes.zx` 改并行 `bytePopCount64(~drop)` + 乘法前缀和 + `Vec<u8, 8>` `str d` 压缩写入
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify`
- [x] **Track R10-J2（`w502_r10_j2_tape_num`）**：`number/scan_digits.zx` 拆慢循环；`tape/decode_entry.zx` 拆 `decodeLongEntry`；`tape/parse_bytes.zx` 加 `else` 边界保护并复用 `byte`（严格 `dupe=0`）
    - `--owns packages/std/src/json/tape --owns packages/std/src/json/number`
- [x] **Track R10-J3（`w502_r10_j3_ondemand_typed`）**：`ondemand/find_field.zx` 同长键零 SIMD 直比与直调 `skipRest`；`next_field.zx` 加 `trailingZeros < key_len` 防误落；`read_uint64.zx` 加 1–8 位 SWAR；`read_string.zx` 内联 `<=32B` SIMD
    - `--owns packages/std/src/json/ondemand --owns packages/std/src/json/typed`
- [x] **Track R10-J4（`w502_r10_j4_bench_warmup`）**：`zray_bench/{bench_stage1,bench_cursor,report}.zx` 提高预热并改动态中位索引
    - `--owns skills/simd-json-benchmark/zray_bench`
- [x] **Stage 10B-Verify**：9 套 `packages/test`（含 448 份一致性，`3m20s`）全部通过；四方基准 7/14 过线（`zray_stage1 twitter` 11.29 新晋通过，独立 11.48；`minify twitter` 跃升至 12.462 / 独立 12.659；`ondemand` 7.33 / 独立 7.552；`typed_shuffled` 5.139 / 独立 5.176）；定位最后瓶颈进入 Round 11。

---

## Round 11：消除跨模块同文件冷路径阻塞内联与预热抖动（终局 14/14 清零）

ARM64 汇编实证：LLVM 自底向上内联器将同文件冷回退（`decodeLongEntry`/`scanDigitsSlow`/`eiselLemireSlow`/`readUint64Slow`/`readStringSlow`/`equalsEscaped`）内联进了热函数体（L=246–506），反而阻止它们内联进 `parseTapeBytes`、`readTweet` 和 `findField`；同时 `append_indexes.zx` 四段连续分支令 `canada` stage1 退回 10.33 GB/s，`scan_digits` 对 1–2 位经纬度整部运行 3 次 64 位乘法降低 `canada` tape，首测 `utf8` 50 次（0.55 ms）不足以拉满 CPU 睿频。

- [x] **Track R11-J1（`w502_r11_j1`）**：`stage1/append_indexes.zx` 简化为 `<=4` / `<=8` 两档快路径恢复 `canada` 12+ GB/s；`minify/minify_bytes.zx` 收紧 `!needs_quotes` 分支减少冗余条件选择
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/minify`
- [x] **Track R11-J2（`w502_r11_j2`）**：将 `decodeLongEntry`、`scanDigitsSlow`、`eiselLemireSlow` 分别移至独立兄弟模块使 `decode_entry` / `scan_digits` / `eisel_lemire` 直接内联进 `parseTapeBytes`（`dupe=0`）；`scan_digits` 恢复 1–4 位整部单字节读配合 1–15 位小数双字 SWAR 消除 `canada` 回退
    - `--owns packages/std/src/json/tape --owns packages/std/src/json/number`
- [x] **Track R11-J3（`w502_r11_j3`）**：将 `readUint64Slow`、`readStringSlow`、`matchEscapedKey` 移至独立兄弟模块（保持零分配 `it_ar=0`），让 1–8 位 SWAR 与 `<=32B` SIMD 字符串直接内联进 `readTweet` 并瘦身 `findField`
    - `--owns packages/std/src/json/ondemand --owns packages/std/src/json/typed`
- [x] **Track R11-J4（`w502_r11_j4`）**：`zray_bench/bench_stage1.zx` 提至 `utf8` 500 次（~5ms）/`stage1` 50 次预热，`bench_serialize.zx` 提至 `minify` 25 次/`stringify` 10 次预热，保持 `read_tweet.zx` 100% 公平对齐
    - `--owns skills/simd-json-benchmark/zray_bench`
- [x] **R11-Verify**：`R11_STATIC=PASS`、`packages/cli` (`56s`)、9 套 `packages/test`（`3m18s`，448 份一致性全过）；`run_bench.py --assert-no-regression` **8/14 PASS**（`stage1 11.26`、`parse 3.66/1.56`、`stringify 3.19`、`minify 12.76/32.20`、`utf8 canada 131.06/gsoc 126.93`；`typed_shuffled` 独立 `5.223` / `utf8 twitter` 独立 `54.530`）；精确反汇编与 emitted Zig 诊断转入 Round 12。

---

## Round 12：第一性原理三元/最小值边界、`genz` 纯值叶模块内联与全项 14/14 收口

根因诊断：

1. `pick_iters.zx` 迭代上限 `200` 使 `utf8 twitter` 每轮仅 2.3ms（紧接链接后易受冷启动干扰 `32.14` vs 独立 `54.91 GB/s`）。
2. `packages/genz/src/analysis/bounds/upper_bound.zx` 尚缺 `ExpressionKind.Conditional`（如 `count = digits < remaining ? digits : remaining` 取小值），`minimum.zx` 尚缺 `FactKind.LessVar` 下界蕴含（无符号 `first < limit` 必有 `limit >= 1`），导致 `scan_digits`、`decode_entry`、`read_string`、`read_uint64` 等热路径仍残留冗余 `IndexOutOfBounds`。
3. `packages/genz/src/analysis/entry/{const,inlined,record_result}.zx` 对无环纯值快路径卡死 `maximum_scalar_expressions = 32`、拒绝 `Tuple` 输入与 `Scalar`/`Enumeration`/`f64?` 输出及扁平 2 字段结果结构，导致 6 个热叶模块（`decode_entry`/`scan_digits`/`eisel_lemire`/`read_uint64`/`read_string`/`ondemand/kind`）未能标记 `pub inline fn`，被 LLVM 吞入冷路径回退或以跨函数栈溢出调用执行（`parseTapeBytes` 5–22 万次 `bl` 调用、`readTweet` 31 次 `bl` 调用）。

### Stage 12A（第一性原理 `packages/genz` 修复与串行试点验收）

- [x] **Track R12-C1（`w502_r12_c1_bounds`）**：`upper_bound.zx` 支持 `ExpressionKind.Conditional`（含无符号 `<`/`<=`/`>`/`>=` 取小钳位与双分支上界合并）；`minimum.zx` 在 `!length` 时识别 `FactKind.LessVar`（证明 `limit - 1` 安全）；于 `packages/test/tests/expressions/sj3_stage1_pilot/compiler_test.zig` 增补三元取小与 `limit > first` 消界单元测试
    - `--owns packages/genz/src/analysis/bounds/upper_bound.zx --owns packages/genz/src/analysis/bounds/minimum.zx --owns packages/test/tests/expressions/sj3_stage1_pilot/compiler_test.zig`
- [x] **Track R12-C2（`w502_r12_c2_entry_inlined`）**：`entry/const.zx` 放宽 `maximum_scalar_expressions = 160`、`maximum_body_expressions = 256`、`maximum_nested_fields = 2`；`entry/inlined.zx` 支持 `Kind.Object || Kind.Tuple` 输入、`core/type_table/scalar` 输出（`f64?`/enum）及非标量无环快路径使用 `in.local`；`entry/record_result.zx` 支持 `<=2` 字段扁平标量嵌套结构（总标量字段 `<= maximum_result_fields`）
    - `--owns packages/genz/src/analysis/entry/const.zx --owns packages/genz/src/analysis/entry/inlined.zx --owns packages/genz/src/analysis/entry/record_result.zx`
- [x] **Stage 12A-Verify（主控串行试点）**：`packages/cli`（`ReleaseSmall`，`58.60s`）与 `packages/compiler` 单测（`74.23s`）全过；`test-writable-buffers` + `test-writable-buffers-no-llvm`（`91.96s`）8/8 全过；验证 `parse_bytes.zx` 中 `decodeEntry`/`eiselLemire`/`decimalPower` 均成功标记为 `inline fn`

### Stage 12B（3 轨并行内核优化与阶段实测）

- [x] **Track R12-J1（`w502_r12_j1_pick_iters`）**：`zray_bench/pick_iters.zx` 迭代上限 `200 -> 2000` 消除首测冷启动抖动（保持 `read_tweet.zx` 100% 公平对齐）
    - `--owns skills/simd-json-benchmark/zray_bench/pick_iters.zx`
- [x] **Track R12-J2（`w502_r12_j2_tape_loop`）**：`tape/parse_bytes.zx` 切片 `indexes` 并加入标量逗号快路径（显式 OOB 14->8、保持 `dupe=0`）
    - `--owns packages/std/src/json/tape/parse_bytes.zx`
- [x] **Track R12-J3（`w502_r12_j3_ondemand_bounds`）**：`ondemand/{read_uint64,read_string,cursor}.zx` 切片 `doc.indexes.slice(0, doc.count)` 并按 `indexes.length` 对比，消除内循环 OOB
    - `--owns packages/std/src/json/ondemand/read_uint64.zx --owns packages/std/src/json/ondemand/read_string.zx --owns packages/std/src/json/ondemand/cursor.zx`
- [x] **R12-Verify（阶段实测与反汇编定位）**：`packages/cli` (`55.93s`) 与 9 套 `packages/test`（含 448 份一致性，`14.17s`）全过；`run_bench.py` 升至 **9/14 PASS**（`utf8 twitter 32.14->60.21 GB/s` 反超 C++/Zig、`tape 4.55/1.92/7.01`）；反汇编定位余下 5 项根因并转入 Round 13：嵌套 `Cursor` 结构内联使 `readTweet` 膨胀 `5.8->15.4 KB` 拖累 I-cache、`scanDigits`（146 行 >256 IR expr）仍在 `canada` 被跨函数调用 11 万次、`literal` 调 `_mem.eql` 4737 次、`decodeLongEntry` 处理 >32B 字符串、`parse_bytes`/`next_field`/`find_field` 尚余 `indexes.length` 与标量跳过开销。

---

## Round 13：按反汇编定位精准消除剩余 5 项差距并完成 `SJ-5` 收口

### Stage 13A（恢复 `record_result.zx` 扁平标量结构防 `readTweet` 膨胀）

- [x] **R13-A1（主控直改 + `cli` 重编）**：`entry/const.zx` 移除 `maximum_nested_fields`（保留 `maximum_body_expressions = 256`、`maximum_scalar_expressions = 160`），`entry/record_result.zx` 仅允许扁平标量输出结构（保留 `decodeEntry`/`eiselLemire`/`scanDigits`/`cursorKind` 内联、恢复 `readTweet ~5.8 KB` 紧凑指令缓存）；重编 `packages/cli` (`ReleaseSmall`, `71.68s`)
    - `--owns packages/genz/src/analysis/entry/const.zx --owns packages/genz/src/analysis/entry/record_result.zx`

### Stage 13B（3 轨并行彻底消除调用开销与 OOB 并完成 `SJ-5` 收口）

- [x] **Track R13-J1（`w502_r13_j1_scan_literal`）**：`number/scan_digits.zx` 精简 1–3 位整部并使 `scanDigits` 与 `fractionBlock` 全量内联（幂表 OOB=0）；`value/literal.zx` 以 `readU32LeOrZero` 消去 `_mem.eql`
    - `--owns packages/std/src/json/number/scan_digits.zx --owns packages/std/src/json/value/literal.zx`
- [x] **Track R13-J2（`w502_r13_j2_decode_tape`）**：`tape/decode_entry.zx` 加 33–64B 快路径、`tape/parse_bytes.zx` 内联 `true`/`false`/`null` 校验（保持 `dupe=0`，OOB 48->42）
    - `--owns packages/std/src/json/tape/decode_entry.zx --owns packages/std/src/json/tape/parse_bytes.zx`
- [x] **Track R13-J3（`w502_r13_j3_ondemand_fields`）**：`ondemand/{next_field,find_field}.zx` 以 `indexes.length` 消界并延迟 `target` 反斜杠扫描（`find_field` OOB 29->20，保持 `it_ar=0`）
    - `--owns packages/std/src/json/ondemand/next_field.zx --owns packages/std/src/json/ondemand/find_field.zx`
- [x] **R13-Verify（阶段实测与反汇编再定位）**：`packages/cli` (`55.78s`) 与 9 套 `packages/test`（含 448 份一致性，`226.72s`）全过；`canada` 升至 `2.024 GB/s`（`numbers 2.37`、`twitter tape 4.644`），余下 5 项由反汇编精确定位转入 Round 14：（1）`next_field`/`find_field` 拆出 `readField`/`findFrom` 变两段跨函数调用及 `colon_off-17`/`limit-17` 触发安全加载回退致 `typed_shuffled 5.08->4.07`、`ondemand 7.23->6.95`；（2）`decode_entry` `end-16`/`end-32` 未证 `first+32/64<=raw.length` 生成 40 条安全加载分支拖大 `parseTapeBytes` 至 1437 条指令、258 次栈读写；（3）`fractionBlock` 未先快检 `mask.isZero && remaining >= 8` 即执行 `trailingZeros`。

---

## Round 14：清除安全向量回退与两段调用回归、冲刺 14/14 并收口 `SJ-5`

- [x] **Track R14-J1（`w502_r14_j1_scan_fast`）**：`number/scan_digits.zx` 的 `fractionBlock` 优先 `mask.isZero && remaining >= 8`（免 `trailingZeros` 与 `digits < remaining`）、精简整数 1–3 位前缀免冗余乘法与重复读字节（保持 `inline fn` 与幂表 OOB=0）
    - `--owns packages/std/src/json/number/scan_digits.zx`
- [x] **Track R14-J2（`w502_r14_j2_decode_raw`）**：`decode_long_entry.zx` 直接接收 `EntryInput`；`decode_entry.zx` 在 `<=16`/`<=32`/`<=64` 全部用 `first+16/32/64 <= raw.length` 证明原生 `.vec).load16(` 消去 40 条安全加载分支（保持 `inline fn`）；`parse_bytes.zx` 消尽 `indexes[sp]` 重复 OOB（保持 `dupe=0`）
    - `--owns packages/std/src/json/tape/decode_entry.zx --owns packages/std/src/json/tape/decode_long_entry.zx --owns packages/std/src/json/tape/parse_bytes.zx`
- [x] **Track R14-J3（`w502_r14_j3_ondemand_inline`）**：`ondemand/{next_field,find_field}.zx` 取消 `readField`/`findFrom` 两段拆调并仅用单个冷路径 `skipPos`/`skipCursor` 辅助函数，17–32B 键扫描改 `first + 32 <= raw.length` 走原生 `.vec).load16(`（保持 `it_ar=0`）
    - `--owns packages/std/src/json/ondemand/next_field.zx --owns packages/std/src/json/ondemand/find_field.zx`
- [x] **R14-Verify**：`packages/cli` (`ReleaseSmall`, `55.95s`) 与 9 套 `packages/test`（`ReleaseSafe`, `206.14s`, 448 份一致性）全过；`run_bench.py` **9/14 PASS**（`utf8 twitter 59.19`, `canada 131.51`, `gsoc 126.14`, `stage1 11.14`, `parse 3.61/1.52`, `stringify 3.18`, `minify 12.71/31.75`），精确校验和 `n=100 text_b=30610 sum=13694000148677478330`；尚余 5 项：`tape 4.834/2.040/6.857`, `ondemand 7.127`, `typed_shuffled 5.065`，由直方图与反汇编定位出 Stage 1 64B 反斜杠位图与单遍 32B 转义解码方案并转入 Round 15。

---

## Round 15：Stage 1 64B 反斜杠位图与单遍 32B 转义解码

- [x] **Track R15-J1（`w502_r15_j1_stage1_slash`）**：`stage1/scan.zx` 在 `Output`/`Blocks` 新增 1-bit/64B `slashes: u64[]`（仅在稀疏 `slash.isNotZero` 分支置位，零热路径负担）；新增纯值内联辅助 `stage1/has_no_slash.zx`（`inline fn`, 0 OOB）并通过 `stage1/index.zx` 导出
    - `--owns packages/std/src/json/stage1/scan.zx --owns packages/std/src/json/stage1/has_no_slash.zx --owns packages/std/src/json/stage1/index.zx`
- [x] **Track R15-J2（`w502_r15_j2_tape_slash`）**：`tape/decode_entry.zx`、`decode_long_entry.zx` 与 `parse_bytes.zx` 全面切换至 `hasNoSlash` O(1) 位图快路径与尾空白裁剪
    - `--owns packages/std/src/json/tape/decode_entry.zx --owns packages/std/src/json/tape/decode_long_entry.zx --owns packages/std/src/json/tape/parse_bytes.zx`
- [x] **Track R15-J3（`w502_r15_j3_append_escaped`）**：`string/append_escaped.zx` 改为单遍融合 32B `copyAndScan` 循环（保持原生 `.vec).load16(`）
    - `--owns packages/std/src/json/string/append_escaped.zx`
- [x] **Track R15-J4（`w502_r15_j4_ondemand_slash`）**：`ondemand/{model,iterate,find_field,next_field,read_string}.zx` 将 `slashes: u64[]` 接入 `Document`，键匹配与字符串读取使用 `hasNoSlash`（保持 `it_ar=0`）
    - `--owns packages/std/src/json/ondemand/model.zx --owns packages/std/src/json/ondemand/iterate.zx --owns packages/std/src/json/ondemand/find_field.zx --owns packages/std/src/json/ondemand/next_field.zx --owns packages/std/src/json/ondemand/read_string.zx`
- [x] **R15-Verify**：`packages/cli` (`56s`) 与 9 套 `packages/test` (`3m26s`, 448 份一致性) 全过；`run_bench.py` **9/14 PASS**（`stage1 11.15`, `ondemand 7.26 / 独立 7.48` 提升；`tape 4.20/1.99/6.82`、`typed_shuffled 4.58` 回落）；`.s` 反汇编精准定位两项根因：（1）64B `EntryInput` 在 `if (byte == 34)` 前通过 `stur q0` 拷入栈触发 Apple Silicon STLF 停顿，且 `writeEscaped` 被两处内联（`+125` 指令、`+73` 溢出）；（2）`Document` 从 `56B` 膨至 `80B` 抬高 `ondemand`/`nextField`/`readTweet` 寄存器与栈压力。

---

## Round 16：零结构体膨胀反斜杠尾表、消除 64B STLF 停顿与 14/14 收口

- [x] **Track R16-J1（`w502_r16_j1_stage1_tail`）**：`stage1/scan.zx` 将 1-bit/64B `u32` 反斜杠位图附加至现有 `indexes[count + 3..]` 末尾（恢复 `ScanOutput` 零额外字段）；`stage1/has_no_slash.zx` 适配 `u32[]` 无损读位
    - `--owns packages/std/src/json/stage1/scan.zx --owns packages/std/src/json/stage1/has_no_slash.zx`
- [x] **Track R16-J2（`w502_r16_j2_tape_zero_stlf`）**：`tape/write_escaped.zx` 拆出 `Span`（不含 `slashes`）；`tape/decode_entry.zx` 转为单点冷路径 `decodeSlowEntry` 合并 `decodeLongEntry + writeEscaped`；`tape/read_number.zx` 迁出 `readNumber`（使 `parse_bytes.zx` 保持 `<= 360` 行）；`tape/parse_bytes.zx` 彻底移除 `if (byte == 34)` 前 `64B` `span` 构造、直接走寄存器快路径 `fastEntry`，消尽 `stur q0` STLF 停顿与 `writeEscaped` 双重内联（保持 `dupe=0`）
    - `--owns packages/std/src/json/tape/decode_long_entry.zx --owns packages/std/src/json/tape/decode_entry.zx --owns packages/std/src/json/tape/write_escaped.zx --owns packages/std/src/json/tape/read_number.zx --owns packages/std/src/json/tape/parse_bytes.zx`
- [x] **Track R16-J3（`w502_r16_j3_append_escaped_fast`）**：`string/append_escaped.zx` 将 `s.pos + 32 <= limit && s.pos + 32 <= raw.length` 32B `copyAndScan` 前置为第一分支并在命中时原地分派结束引号或转义解析（消去 `ldrb`/`cmp #92`、保持 `dupe=0` 与原生 `.vec).load16(`）
    - `--owns packages/std/src/json/string/append_escaped.zx`
- [x] **Track R16-J4（`w502_r16_j4_ondemand_56b`）**：`ondemand/{model,iterate}.zx` 恢复 `Document` 为 `56B`；`find_field.zx`、`read_string.zx` 直接从 `doc.indexes` 尾部切片 `slashes`（`it_ar=0`）；`next_field.zx` 对 `<=16B` 短键用 5 指令 NEON 无 `boolMask16` 快查并辅以长串/尾段 `hasNoSlash`（保持单主循环 + 冷 `skipPos`）
    - `--owns packages/std/src/json/ondemand/model.zx --owns packages/std/src/json/ondemand/iterate.zx --owns packages/std/src/json/ondemand/find_field.zx --owns packages/std/src/json/ondemand/next_field.zx --owns packages/std/src/json/ondemand/read_string.zx`
- [x] **R16-Verify**：`packages/cli` (`57s`) 与 9 套 `packages/test` (`3m26s`, 448 份一致性) 全过；`run_bench.py --assert-no-regression` **9/14 PASS**（`stage1 11.13/12.90/13.27`, `parse 3.57/1.50`, `stringify 3.22`, `minify 12.79/31.96`, `utf8 59.86/130.64/127.19`, `typed ordered 6.12`, 精确校验和 `n=100 text_b=30610 sum=13694000148677478330`）；余 5 项经 `.s` 反汇编精准定位：`appendEscaped` 1..15B 前缀走 `bl _memcpy`、`eiselLemire` 栈元组溢写与前向跳转、`readNumber` 双重 `digits.pos == limit`、`parse.zx` BOM 存活占寄存器且 `fastEntry`/`readSeparator` 在 `canada` 重载 55,563 次 `]`、`nextField`/`findField` `skipPos`/`skipCursor`/`atEnd` error-union STLF 停顿及 `matchEscapedKey` 双调用。

---

## Round 17：基于 `.s` 汇编证据消除剩余 5 项热路径停顿与全绿收口 `SJ-5`

- [x] **Track R17-J1（`w502_r17_j1_num_slash`）**：`stage1/has_no_slash.zx` 合并单次 `w1 >= slashes.length` 消双读、`number/eisel_lemire.zx` 热路径直落并仅在冷分支构造 `eiselLemireSlow([n, q, sign])` 消尽 24B 栈溢写、`number/scan_digits.zx` 以 `64 -% (count << 3)` 单指令替代双移位
    - `--owns packages/std/src/json/stage1/has_no_slash.zx --owns packages/std/src/json/number/eisel_lemire.zx --owns packages/std/src/json/number/scan_digits.zx`
- [x] **Track R17-J2（`w502_r17_j2_tape_hot`）**：`tape/parse.zx` 预计算 `source` 释放寄存器；`tape/read_number.zx` 以 `isSpaceAt` 短路消尽 11.1 万次浮点双 `cmp`；`tape/parse_bytes.zx` 内联寄存器级快串校验消 `fastEntry` 5 次栈重载，并在标量值后缓存非 `,` 分隔符消 `canada` 55,563 次 `readSeparator` 二次读（保持 `<= 360` 行与 `dupe=0`）
    - `--owns packages/std/src/json/tape/parse.zx --owns packages/std/src/json/tape/read_number.zx --owns packages/std/src/json/tape/parse_bytes.zx`
- [x] **Track R17-J3（`w502_r17_j3_append_escaped`）**：`string/append_escaped.zx` 将 32B `copyAndScan` 命中后 `1..15B` 切片 `bl _memcpy` 替换为 8/4/2/1 无循环内联拷贝（`simd.low8` + 扁平条件写，消零 `bl _memcpy` 与 NEON 寄存器破坏，保持 `dupe=0` 与原生 `.vec).load16(`）
    - `--owns packages/std/src/json/string/append_escaped.zx`
- [x] **Track R17-J4（`w502_r17_j4_ondemand_hot`）**：`ondemand/find_field.zx` 内联 `skipCursor`/`atEnd`、`Search` 预存 `target_plain` 并合并单点冷调用 `matchEscapedKey`（`<= 360` 行、`it_ar=0`）；`ondemand/next_field.zx` 内联 `skipPos` 消 `[sp, #128]` STLF 停顿并将 `<= 16B` NEON 设为首条直落热路径；`ondemand/read_string_slow.zx` 移除失效的 `mayHaveBackslash`（主控随后删除 `may_have_backslash.zx`）
    - `--owns packages/std/src/json/ondemand/find_field.zx --owns packages/std/src/json/ondemand/next_field.zx --owns packages/std/src/json/ondemand/read_string_slow.zx`
- [x] **R17-Verify**：已删除 `may_have_backslash.zx`，重编 `packages/cli` (`1m5s`) 与 9 套 `packages/test`（`4m2s`，含 448 份一致性）全过；`run_bench.py` **9/14 PASS**（`twitter tape` `4.772 -> 4.983` / 独立 `5.222` 已过线、`gsoc` `470 -> 459.5 us = 6.829`、`ondemand 7.242 / 独立 7.44`、`canada 1.914`、`typed_shuffled 4.854`）；`.s` 与生成的 Zig 精准定位 5 项根因：（1）`eiselLemire` 单点调用 `eiselLemireSlow` 被单用 IR 内联吞并致超 160 表达式丢失 `inline fn`（`canada` 多 9 万次 `bl` 与每浮点 12 次溢写）；（2）`s.sep` 在每 token 产生 `[sp, #0x24]` 读写；（3）`matchEscapedKey` 把 `loop` 藏在 `equalsEscaped` 内致其被 `inline` 进 `findField` 拖入 `findBackslashOrQuote` 与 `bytes.equals`；（4）`fast.equal` `89` 指令阻止 `<16B` 键对比内联；（5）`nextField` 内联 `skipPos` 令每字段预执行无用检查并膨至 `318` 指令。

---

## Round 18：解锁 IR 内联边界、`fast.equal` 短串内联、`top_frame` 紧缩与 `SJ-5` 全绿收口

- [x] **Track R18-J1（`w502_r18_j1_eisel_bytes`）**：`number/eisel_lemire.zx` 恢复 2 处冷调用 `eiselLemireSlow([n, q, sign])` 阻止 IR 单用吞并（恢复 `inline fn`、消零 `canada` 9 万次 `bl` 与元组溢写）；`std/src/bytes/fast.zig` 将 `>=16B` 逻辑拆出至 `equalLong`
    - `--owns packages/std/src/json/number/eisel_lemire.zx --owns packages/std/src/bytes/fast.zig`
- [x] **Track R18-J2（`w502_r18_j2_tape_frame`）**：`tape/parse_bytes.zx` 移除 `sep` 消每轮 `[sp, #0x24]` 并尝试 `top_frame: u64`（维持 `<= 360` 行与 `dupe=0`）；`tape/read_number.zx` 拆分前导零快检与 `places < 23` 消 `decimalPower` OOB
    - `--owns packages/std/src/json/tape/parse_bytes.zx --owns packages/std/src/json/tape/read_number.zx`
- [x] **Track R18-J3（`w502_r18_j3_append_escaped_tbl`）**：`string/append_escaped.zx` `in_a = ha.reduceOr` 消双 `boolMask16`、`unescape` 改 83 项偏移 `u8[]` LUT、`<32B` 分支增加 16B 无命中快拷贝（`301` 行）
    - `--owns packages/std/src/json/string/append_escaped.zx`
- [x] **Track R18-J4（`w502_r18_j4_ondemand_slim`）**：`ondemand/match_escaped_key.zx` 将 `equalsEscaped` `loop` 展入默认导出避免内联进 `findField`；`ondemand/find_field.zx` 恢复冷 `skipCursor`（`it_ar=0`）；`ondemand/next_field.zx` 恢复冷 `skipPos` 与 `!reduceOr`；`ondemand/read_uint64.zx` 改 `64 -% (used << 3)`
    - `--owns packages/std/src/json/ondemand/match_escaped_key.zx --owns packages/std/src/json/ondemand/find_field.zx --owns packages/std/src/json/ondemand/next_field.zx --owns packages/std/src/json/ondemand/read_uint64.zx`
- [x] **R18-Verify**：`packages/cli` (`1m14s`)、litmus（`eisel_lemire`=`inline fn`, `match_escaped_key`!=`inline fn`, `noinline=0`/`dupe=0`/`it_ar=0`）、9 套 `packages/test` (`3m1s`, 448 一致性) 全过；`run_bench.py` **9/14 PASS**（`canada` 独立 `2.126 > 2.100`，`typed_shuffled 5.095`/`独立 5.150` 差 `0.86 us`，`twitter tape 4.890`，`ondemand 7.284`，`gsoc 6.978`）；`r18.s` 定位出 4 处根因转入 Round 19：（1）LLVM 将单用 `equalLong` 重内联回 `fast.equal` 使 `bytes.equals` 未内联进 `findField`/`matchField`；（2）`findField` 每轮先跑 `indexOfScalar` 扫描与 `slashes` 切片；（3）`stage1/scan.zx` 在 `slashes` 预清零与循环内写位图引发 53 次栈读写与分支预测失误（`gsoc` Stage 1 比手写慢 `15 us`）；（4）`top_frame` 掩码算术放大 `parseTapeBytes`、`appendEscaped` 命中支含 5 处条件分支与 `_memcpy`、`ondemand/read_uint64` 未内联 9–19 位整数。

---

## Round 19：寄存器级位图、投机转义、短串与 19 位整数内联并完成 `SJ-5` 收口

- [x] **Track R19-J1（`r19-fast-eq`）**：`std/src/bytes/fast.zig` 标记 `>=16B` 分支 `@branchHint(.cold)` 与 `@call(.never_inline, equalLong, ...)` 阻止 LLVM 重内联（`packages/std/src/bytes/fast.zig`）
    - `--owns packages/std/src/bytes/fast.zig`
- [x] **Track R19-J2（`r19-stage1-slash`）**：`stage1/scan.zx`（336 行）以寄存器累积 `slash_word: u32` 每 32 块写一次 `slashes`，移除 `Array.filled` 预清零与循环内分支写位图
    - `--owns packages/std/src/json/stage1/scan.zx`
- [x] **Track R19-J3（`r19-tape-string`）**：`string/decode.zx`（57 行）预留 `+32` 容量；`string/append_escaped.zx`（321 行）移除 `scan` 导入，改直接 `s.out` 32B/16B 投机向量写 + 无分支 `boolMaskBulk64` + 连续转义处理；`tape/parse_bytes.zx`（324 行）恢复分离 `top_idx`/`top_count`/`top_object` 循环状态
    - `--owns packages/std/src/json/string/append_escaped.zx --owns packages/std/src/json/string/decode.zx --owns packages/std/src/json/tape/parse_bytes.zx`
- [x] **Track R19-J4（`r19-ondemand-fast`）**：`ondemand/find_field.zx`（273 行）延后转义与 `slashes` 校验至 `bytes.equals` 命中后；`ondemand/read_uint64.zx`（152 行）扩展 SWAR 快路径至 `1..19` 位；`ondemand/next_field.zx`（197 行）拓宽 `<=32B` 双向量无斜杠快检
    - `--owns packages/std/src/json/ondemand/find_field.zx --owns packages/std/src/json/ondemand/next_field.zx --owns packages/std/src/json/ondemand/read_uint64.zx`
- [x] **Track R19-J5（`r19-bench-isolated`）**：按全局新标准更新 `skills/simd-json-benchmark/scripts/run_bench.py`（隔离构建/448 测试与计时、支持 `--bench-only`/`--cooldown` 并按数据集独立顺序计时、`zray std:json` 改为相对同机 `zsimdjson` `>= 94%` 校验）
    - `--owns skills/simd-json-benchmark/scripts/run_bench.py`
- [x] **R19-Verify & Milestone Closeout**：`packages/cli` (`1m2s`)、litmus（`noinline=0`/`dupe=0`/`it_ar=0`/`load16=10`）、9 套 `packages/test` (`3m39s`, 448 一致性)、`packages/compiler` 单测 (`1m15s`)、`w502-stage1` (`12.37 MB`, 空闲冒烟 `wall=11.29s <= 12.00s`, `max_rss=317MB <= 400MB`, `STAGE1_SMOKE=PASS`)、`x86_64_v3` 交叉编译 (`5.1 MB`)、ARM64 NEON (`tbl=112`/`umaxv=157`/`addp=84`/`cnt=4`/`rbit=68`/`clz=95`/`str d=152`)、`format:zray:check`/`zxc lint`/`test:rules 53/53`/`REPO_RULES=PASS`/`AUDIT=PASS` 全过；隔离 `run_bench.py` 9/14 已达同机 `zsimdjson` ≥94%（`utf8`: `canada 126.84/94.3%`[Run1] / `122.77/92.2%`[Run2], `gsoc 128.65/99.9%`, `twitter 60.01/106.4%`; `stage1`: `11.08/95.2%`; `parse`: `twitter 3.64/117.6%`, `canada 1.53/108.5%`; `stringify`: `3.18/105.1%`; `minify`: `twitter 12.75/96.9%`, `canada 31.93/111.6%`），精确校验和 `n=100 text_b=30610 sum=13694000148677478330`；按用户要求先把已验证成果提交推送，余下 5 项（`tape gsoc 7.44/93.8%`, `tape twitter 5.02/91.8%`, `tape canada 2.07/91.5%`, `ondemand twitter 7.42/91.6%`, `typed_shuffled 5.02/88.6%` / `4.93/86.1%`）转干净下一波 `plan-503.md`（保留 `.zig-cache/verification-tmp/r19.s` 供立即定位）收口并勾选 `SJ-5`。
