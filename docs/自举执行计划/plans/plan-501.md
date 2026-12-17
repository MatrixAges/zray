# 独立待办计划：纯 RX/ZX 高性能重写 `packages/std/src/json/`（`SJ-4`）

> **对应定位**：`SJ-4`（基于新晋升的 `w500-stage3` `stage0` 引导器，以纯 ZX 原子内核与 RX 应用编排全面重写 `packages/std/src/json/`，对齐 [zsimdjson](../../../skills/simd-json-benchmark/zsimdjson/src/root.zig) 全套算法并彻底消除 `stringify_value.zx` 在 `zxc build --mode app` 下的 `ownership-conflict`；保持 `execution_test.zig` 100% 兼容并补齐应用级 E2E 测试，不设任何手写 `.zig` 桥或 `mutable_opaque`/`zig:*` 越界；遵循 `WAY.md` 先 Phase 1 试点验证、再 Phase 2 扩面）。
> **当前引导器**：`.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap`（`12.20 MB` / `12,788,336 B`，SHA-256 `a48057c2c10cbfbeec18bb8977d5b62a8605b27365b2acc18b9ef7e82f2a10fd`）。
> **执行原则**：先做计划再实施；执行中如遇阻塞或实测反馈，先更新本计划再调整执行，严禁先写代码后补计划；所有 worker 严禁运行 `zig build`/`zig test`、裸跑无路径 `zxc format --write`、轮询或使用 worktree；`.zx`/`.rx` 文件严格零注释、`<= 360` 行。

---

## Phase 1：兼容核心试点与零 `ownership-conflict`（先试点再扩面）

- [x] **Track 1（`w501_stage1_number`）**：`stage1/` 与 `number/`
    - `--owns packages/std/src/json/stage1 --owns packages/std/src/json/number`
    - `stage1/`: 迁移 64B SIMD UTF-8 `check_utf8.zx` / `validate_utf8.zx` 与融合 `scan.zx`（4 路投机排空 + `assumeCapacitySlice` + NEON `pmull`）。
    - `number/`: 迁移 SWAR + Clinger + Eisel-Lemire 数值表格与 `parse_f64.zx`（RFC 8259 严格语法与非有限值拒绝 + `std:float.parse64` 高精度回退），补充 `parse_tape.zx`（区分 `int64`/`uint64`/`double` 位编码）。

- [x] **Track 2（`w501_string`）**：`string/` 32B SIMD 字符串零拷贝与转义解码
    - `--owns packages/std/src/json/string`
    - 32B `boolMaskBulk64` 反斜杠/引号扫描、无转义直通 `encoding.trustValidatedUtf8Slice` 零拷贝切片、带转义线性单缓冲写入与 UTF-16 代理对/非法 Unicode 转义精确校验（`InvalidUnicodeEscape`/`InvalidJson`）。

- [x] **Track 3（`w501_value`）**：`value/` Stage 1 索引驱动迭代式 `JsonValue` 构建与精确错误边界
    - `--owns packages/std/src/json/value`
    - 字面量截断与非法字符区分（`UnexpectedEndOfInput` vs `UnexpectedToken` vs `InvalidJson`）、128 层容器深度严格检查（128 通过、129 抛 `DepthLimitExceeded`）、空 `{}`/`[]` 零分配及非空容器构造成型。

- [x] **Track 4（`w501_stringify`）**：`stringify/` 单函数预分配迭代式 16B SIMD 序列化
    - `--owns packages/std/src/json/stringify`
    - `measure.zx` 校验 128 深度与 `float.isFinite` 并计算缓冲上界；`encode.zx` 在单函数内持有独占 `Array.withCapacity(cap)` + `Array.filled(128, ...)` 迭代栈与 16B `boolMask16` SIMD 转义扫写，`-0.0` 归零为 `"0"`，`indent` 钳制 `<= 8`，彻底消除 `zxc build --mode app` 下的 `ownership-conflict`。

- [x] **P1-Wire & Gate（`w501_wire_p1` + 主控验收）**
    - `--owns packages/std/src/json/parse.zx --owns packages/std/src/json/try_parse.zx --owns packages/std/src/json/stringify.zx --owns packages/std/src/json/stringify_pretty.zx --owns packages/std/src/json/index.zx --owns packages/std/src/json/model.zx`（同时物理移除旧标量 `escape.zx`/`number.zx`/`parse_value.zx`/`string.zx`/`stringify_value.zx`/`unicode.zx`/`whitespace.zx`）。
    - 主控运行 `zxc lint packages/std/src/json`、`test-standard-json`（`source` + `library` 全套含零拷贝与 `checkAllAllocationFailures`）及 `zxc build --mode app --optimize fast` 冒烟确认零 `ownership-conflict` 后，方才展开 Phase 2。

### Phase 1 实测反馈与计划调整（先改计划再执行）

- **问题定位（`test-standard-json` 首跑）**：`packages/compiler/src/zx/modules/standard_sources.zig` 将 `"std:json"` 源码路径挂载为 `"std/src/json/..."`，经 `project.zig` `std.fs.path.resolve(&.{ root_dir, source.path })` 规范化后生成 `"<root_dir>/std/src/json/..."`（例如 `"/project/std/src/json/..."`）；而 `enter.zx`（`restrictedEncoding`）与 `lint/src/policy/filename.zx` 仅放行了 `"std/src/"`、`"packages/std/src/"` 与 `"/packages/std/src/"`，遗漏 `"/std/src/"`，导致真实引用 `"std:json"` 时被误拦。
- **调整措施**：新增 `w501_fix_std_path` 定向修复 [enter.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx) 与 [filename.zx](../../../packages/lint/src/policy/filename.zx)，补齐 `bytes.indexOfText(path, 0, "/std/src/").isNotNull`（同时仍拦截 `"/../"` 越级路径）；因 `packages/compiler` 与 `packages/cli` 均由固定 `w500-stage3` 从源码实时编译生效，本波保持 `w500-stage3` 为 `stage0`，同步核验 `test-standard-json` 与 `test-writable-buffers` 全绿。

---

## Phase 2：高性能全家族扩展（`tape` / `ondemand` / `typed` / `minify` + E2E + `zray_bench`）

- [x] **Track 5（`w501_tape`）**：`tape/` 扁平 `u64[]` Tape DOM 与 `stringifyTape`
    - `--owns packages/std/src/json/tape`
- [x] **Track 6（`w501_ondemand_typed`）**：`ondemand/` 零分配游标 + `typed/` 编译/运行期键长度+高熵字节分发匹配器
    - `--owns packages/std/src/json/ondemand --owns packages/std/src/json/typed`
- [x] **Track 7（`w501_minify`）**：`minify/` 64B SIMD `thintable` 压缩输出
    - `--owns packages/std/src/json/minify`
- [x] **Track 8（`w501_wire_tests_bench`）**：完善 `packages/std/src/json/index.zx` 导出、扩展 `execution_test.zig` 与 `--mode app` 端到端测试、扩展 `skills/simd-json-benchmark/zray_bench/`
    - `--owns packages/std/src/json/index.zx --owns packages/test/build.zig --owns packages/test/build/standard_json.zig --owns packages/test/tests/standard/json --owns skills/simd-json-benchmark/zray_bench`

---

## Phase 3 实测性能诊断与定向优化（先改计划再执行）

首轮 `zray_bench`（`--mode app --optimize fast`）实测基线显示多条路径显著低于 `SJ-5` 目标下限：

- `zray_parse`: `twitter=1.566 ms (0.40 GB/s)`、`canada=503.529 ms (0.0045 GB/s)`（$O(N^2)$ 扩容退化）、`citm=1.013 ms (1.70 GB/s)`、`gsoc=2.549 ms (1.31 GB/s)`、`twitter_shuffled=0.827 ms (0.56 GB/s)`
- `zray_tape`: `twitter=0.838 ms (0.75 GB/s)`、`canada=6.530 ms (0.34 GB/s)`、`citm=1.434 ms (1.20 GB/s)`、`gsoc=1.464 ms (2.27 GB/s)`
- `zray_stringify`: `twitter=1.097 ms (0.58 GB/s)`、`canada=7.724 ms (0.29 GB/s)`、`gsoc=1.839 ms (1.81 GB/s)`
- `zray_minify`: `twitter=96.5 us (6.54 GB/s)`、`canada=211.6 us (10.64 GB/s)`、`citm=167.3 us (10.32 GB/s)`、`gsoc=341.2 us (9.75 GB/s)`
- `zray_ondemand`: `twitter=104.4 us (6.05 GB/s)`、`canada=389.8 us (5.78 GB/s)`、`gsoc=325.2 us (10.23 GB/s)`
- `zray_typed_shuffled`: `twitter=338.5 us (1.87 GB/s)`、`twitter_shuffled=301.7 us (1.55 GB/s)`

根因定位：

1. `value/parse_node.zx` 逐元素调用 `items.push(...).value` 触发 `zx.reserve(len + 1)` $O(N^2)$ 重分配与拷贝（导致 `canada` 503 ms）；
2. `tape/parse.zx` 无转义时仍预分配整份 `raw.length + 16` 字符串缓冲并存在多层小函数/`every` 闭包开销；
3. `string/scan.zx` 在 Stage 1 已验 `< 32` 控制字符后重复执行 32B `controls` 检查，且 `number/` 存在 7 层深嵌套调用与切片分配；
4. `minify/minify.zx` 独立全量跑 `validateUtf8` 且内层循环按 8 路查表未按 16B `0`-mask 快跳；`stringify/encode.zx` 逐串跨函数调用 `nextEscape` 且整数走模板字符串堆分配；
5. `ondemand/next_{field,element}.zx` 对每个字段/元素急切 `skipValue`，且 `zray_bench/{bench_tape,bench_serialize,bench_cursor}.zx` 缺少 warmup 与多轮计时。

按 4 条严格互斥并发轨道推进定向优化：

- [x] **Track P4a（`w501_perf_string_number`）**：去掉 `string/scan.zx` 冗余 `controls` 检查并向量化 32B 扫描；优化 `string/decode.zx` 无转义快速路径；内联 `number/{parse_f64,parse_tape}.zx` SWAR 数字扫描与 Clinger 快速路径
    - `--owns packages/std/src/json/string --owns packages/std/src/json/number`
- [x] **Track P4b（`w501_perf_value_tape`）**：重构 `value/parse_node.zx` 为倍增缓冲 + 空容器零分配路径，消除 `.push()` $O(N^2)$ 退化；优化 `tape/parse.zx` 懒分配与内联热路径（修复 `parseArray`/`parseObject` 私有函数递归环）
    - `--owns packages/std/src/json/value --owns packages/std/src/json/tape`
- [x] **Track P4c（`w501_perf_stringify_minify`）**：将 UTF-8 校验融合进 `minify/minify.zx` 64B 主循环并按 4×16B 快跳空白块；在 `stringify/{encode,measure_value}.zx` 内联 16B 转义扫描与整数原位格式化（修复流缩窄非空 `.orZero` 类型报错）
    - `--owns packages/std/src/json/stringify --owns packages/std/src/json/minify`
- [x] **Track P4d（`w501_perf_ondemand_bench`）**：消除 `ondemand/next_{field,element}.zx` 急切 `skipValue` 仅在未知字段跳过，更新对应测试与 `zray_bench`（补齐长度+高熵字节 typed 分发、warmup 与 `pickIters`）
    - `--owns packages/std/src/json/ondemand --owns packages/std/src/json/typed --owns skills/simd-json-benchmark/zray_bench --owns packages/test/tests/standard/json/fixtures/extended.zx --owns packages/test/tests/standard/json/extended_test.zig`

---

## Phase 4：全量验证、真实吞吐测试、仓规与提交

- [x] **P4-Verify**：
    - `packages/cli` (`ReleaseSmall`): `18,585,920 B` (`17.72 MB`)
    - `packages/test` (`ReleaseSafe`, `test-standard-json` + `test-standard-json-app` + `test-writable-buffers` + `test-simd-vectors` + `test-bitwise-wrapping`): `exit 0` (`2m15s`)
    - `zray_bench` (`--mode app --optimize fast --result discard`):
        - `zray_parse`: `twitter=0.322 ms (1.96 GB/s)`、`canada=3.069 ms (0.73 GB/s, 164x)`、`citm=0.675 ms (2.56 GB/s)`、`gsoc=0.879 ms (3.79 GB/s)`、`twitter_shuffled=0.336 ms (1.39 GB/s)`
        - `zray_tape`: `twitter=0.598 ms (1.06 GB/s)`、`canada=4.443 ms (0.51 GB/s)`、`citm=1.384 ms (1.25 GB/s)`、`gsoc=1.466 ms (2.27 GB/s)`
        - `zray_stringify`: `twitter=0.782 ms (0.81 GB/s)`、`canada=10.127 ms (0.22 GB/s)`、`gsoc=1.901 ms (1.75 GB/s)`
        - `zray_minify`: `twitter=140.5 us (4.50 GB/s)`、`canada=314.0 us (7.17 GB/s)`、`citm=340.6 us (5.07 GB/s)`、`gsoc=545.8 us (6.10 GB/s)`、`twitter_shuffled=68.0 us (6.87 GB/s)`
        - `zray_ondemand`: `twitter=68.5 us (9.22 GB/s)`、`canada=355.0 us (6.34 GB/s)`、`citm=200.8 us (8.60 GB/s)`、`gsoc=301.8 us (11.02 GB/s)`、`twitter_shuffled=58.6 us (7.97 GB/s)`
        - `zray_typed` / `zray_typed_shuffled`: `twitter=176.7 us (3.57 GB/s)`、`twitter_shuffled=176.5 us (2.65 GB/s)`
    - `w501-stage1` (`ReleaseSmall`): `12,837,872 B` (`12.24 MB <= 13.00 MB`)，`STAGE1_SMOKE=PASS wall=11.14s max_rss=340MB`（临时产物已删）
    - `packages/compiler` 单测 (`ReleaseSmall`): `exit 0` (`12s`)；`format:zray:check`、`zxc lint`、`test:rules` (`53/53 OK`) 全绿
