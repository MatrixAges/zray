---
name: simd-json-benchmark
description: 对 zsimdjson（独立纯 Zig SIMD JSON 参考实现）、C++ simdjson、zray std:json（纯 RX/ZX）与 Zig std.json 进行 448 份规范一致性对照、乱序结构体解析及端到端吞吐对比测试。
---

# SIMD JSON 一致性与性能基准套件

用于复现和验证两阶段 SIMD JSON 解析、UTF-8 向量校验、Eisel-Lemire 数值解析、扁平 Tape DOM、On-Demand、编译期乱序结构体直写与 SIMD `minify` / `stringify`，并在整合进 `std:json` 前后对比 C++ `simdjson` 与 `zray` 原生 RX/ZX 构建产物的实际吞吐。

## 目录与隔离约定

- `zsimdjson/`：独立纯 Zig `0.17.1` SIMD 参考库、单测、`simdjson-data` 对照测试与基准程序。
- `cpp_bench/bench.cpp`：C++ `simdjson` 原版一致性 oracle 生成器与对等性能基准。
- `zray_bench/`：纯 RX/ZX 应用基准（`main.rx` + `load.zx` + `bench_parse.zx` + `report.zx`），直接用 `zxc build --mode app --optimize fast` 编译并压测工作区 `packages/std/src/json/`。当前因 `stringify_value.zx` 在 `--mode app` 下触发既有 `ownership-conflict` 暂仅测 `json.parse`，待 `SJ-4` 落地后同步扩展到 `stringify` / `minify` / `parseTyped`。
- `scripts/run_bench.py`：一键拉取上游、跑通 448 份测试并输出四方对比表。
- **隔离约定**：拉取上游仓库（`https://github.com/simdjson/simdjson.git`、`https://github.com/ezequielramis/zimdjson.git`、`https://github.com/simdjson/simdjson-data.git`）时一律使用 `git clone --depth 1 https://...` 写入 git 忽略的 `--scratch-dir`（默认 `tmp/simdjson-lab`）；构建 `zsimdjson` 时统一传 `--cache-dir` / `--prefix` 到临时目录，不在 `skills/` 下遗留 `.zig-cache`、`zig-out` 或二进制文件。

## 快速运行

```bash
# 1) 首次拉取上游（--depth=1 HTTPS）并执行全量一致性测试 + 四方对比基准
python3 skills/simd-json-benchmark/scripts/run_bench.py --fetch-upstream

# 2) 已缓存上游后，直接复跑并开启不退化吞吐底线检查（SJ-5）
python3 skills/simd-json-benchmark/scripts/run_bench.py --assert-no-regression

# 3) 仅运行 zsimdjson 自带单测（无外置语料时自动跳过外部语料用例，其余 RFC/OOM/乱序用例全跑）
(cd skills/simd-json-benchmark/zsimdjson && \
  zig build test --cache-dir ../../../tmp/simdjson-lab/zsimdjson-cache --prefix ../../../tmp/simdjson-lab/zsimdjson-out)

# 4) 验证 x86_64 AVX2/PCLMUL 交叉编译
(cd skills/simd-json-benchmark/zsimdjson && \
  zig build -Dtarget=x86_64-linux-gnu -Dcpu=x86_64_v3 -Doptimize=ReleaseFast \
  --cache-dir ../../../tmp/simdjson-lab/zsimdjson-cache --prefix ../../../tmp/simdjson-lab/zsimdjson-out)
```

## 热循环反汇编检查

确认 `ReleaseFast -Dcpu=native` 下核心扫描生成原生向量指令（ARM64 NEON `tbl` / `tbx` / `addp` / `umaxv` / `rbit`；x86_64 AVX2/SSSE3 `vpshufb` / `vpmovmskb` / `vpclmulqdq`），未退化成标量循环或栈溢出：

```bash
# macOS ARM64 示例（先通过 run_bench.py 或 --prefix 生成二进制）
objdump -d tmp/simdjson-lab/zsimdjson-out/bin/zsimdjson_bench | \
  grep -E "indexUnpadded|classifyBlock64|checkUtf8Bytes" -A 40
```

## `SJ-5` 不退化量化验收底线（Apple M6 · `ReleaseFast` / `--optimize fast`）

- **单独隔离测量**：吞吐验收必须与编译、448 份一致性测试及并行任务隔离，先编好产物并待环境空闲后单独/逐项运行基准（避免编译后热节流与多负载混跑抖动导致误判）。
- **与纯 Zig 对齐口径**：“全过”不要求每项反超纯 Zig 原生实现；在已充分挖掘编译器与算法优化空间、确认无明显继续优化空间的前提下，各项达到同机纯 Zig `zsimdjson` 实测吞吐的 **≥ 94%（允许 ≤ 6% 误差）** 即视作达标，下列数值为 Apple M6 `ReleaseFast` 下的参考底线：
- **UTF-8 校验**：`canada.json` / `gsoc-2018.json`（ASCII 块快路径）≥ `120.0 GB/s`，`twitter.json`（含多字节 UTF-8）≥ `40.0 GB/s`
- **Stage 1 结构索引**：`twitter.json` ≥ `11.0 GB/s`
- **扁平 Tape DOM**：`twitter.json` ≥ `5.2 GB/s`、`canada.json` ≥ `2.1 GB/s`、`gsoc-2018.json` ≥ `7.5 GB/s`
- **按需解析与乱序结构体**：顺序 `twitter_partial_ordered` ≥ `7.6 GB/s`；乱序 `twitter_partial_shuffled` ≥ `5.2 GB/s`（显著高于 C++ On-Demand 重扫 `~4.14 GB/s`）
- **`JsonValue` 兼容树形解析**：`twitter.json` ≥ `2.9 GB/s`
- **`minify`**：`twitter.json` ≥ `12.5 GB/s`
