# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b62a8605b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、生产 `.rx`/`.zx` 新增 `>= 3,000` 行提交与仅测改动相关模块原则。

## Latest Completed Wave

- [wave-500.md](waves/wave-500.md)：对照 [plan-500.md](plans/plan-500.md) 完成 `SJ-3` 预分配可写局部缓冲（`Array.withCapacity`/`Array.filled`/`*AssumeCapacity*`/原地写 + `uniqueness` 独占所有权与 `abi_state`）、`std:` 受控可信 UTF-8 切片（编译器 + Lint 双拒越权）、`simd.boolMaskBulk64` + NEON `pmull`、纯 ZX Stage 1 JSON 试点（`CANADA=12.071` / `GSOC=12.852` / `TWITTER=11.171 GB/s`，零热循环重分配），并完成 Tier 2 三阶段不动点晋升新 `stage0`（`w500-stage3` `12.20 MB`，`STAGE1_SMOKE=PASS wall=11.69s`，`boot_cold=99.50s / 1175.3 MiB`，`calc cold=7.11s / 312.2 MiB`）。

## Next Queue

1. **推进 `SJ-4`（纯 RX/ZX 重写 `packages/std/src/json/`）**：基于新 `stage0` 以 RX 显式编排管线 + 原子 ZX 内核迁移 `zsimdjson` 全套算法（64B Stage 1 索引、lookup4 UTF-8、Eisel-Lemire 数值、32B SIMD 字符串解码、扁平 Tape DOM、按需游标、编译期乱序键跳表结构体直写、`JsonValue` 兼容构建与 SIMD 转义/`minify`），同步消除现行 [stringify_value.zx](../../../packages/std/src/json/stringify_value.zx) 在 `zxc build --mode app` 下的 `ownership-conflict`，保持 `execution_test.zig`（含零拷贝与 OOM 零泄漏）100% 兼容并补齐应用级 E2E 测试。
2. **随后推进 `SJ-5`**：运行 `skills/simd-json-benchmark/scripts/run_bench.py --assert-no-regression` 扩展四方实测（448 份 `simdjson-data` 一致性与 M6 吞吐/反汇编零退化验收）。
3. **紧随 `SJ-5` 推进 `ST-1..12`（[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：先按第一批 `ST-1..6` 将已过独立纯 Zig 验证的 UTF/Base64/Hex、字节与 `LineMap`、`rapidhash`/SWAR 关键字、`fast_float`/`Dragonbox`、向量化随机数与运行时 FMV 以纯 RX/ZX 接入并验收无退化；再依次推进第二批 `ST-7..10`（Compaction 词法、`simdcsv`、Roaring 位图、`libdeflate`）与第三批 `ST-11..12`（Vectorscan 正则、`memcpy`/`memcmp` 尺寸分级降级），每批先独立纯 Zig 测试与基准持平上游 C/C++ 后再按完整子系统并入 RX/ZX。
4. 完成 `SJ` 与 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
