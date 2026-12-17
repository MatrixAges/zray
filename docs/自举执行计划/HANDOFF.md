# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b62a8605b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、生产 `.rx`/`.zx` 新增 `>= 3,000` 行提交与仅测改动相关模块原则。

## Latest Completed Wave

- [wave-501.md](waves/wave-501.md)：对照 [plan-501.md](plans/plan-501.md) 完成 `SJ-4`（纯 RX/ZX 重写 `packages/std/src/json/` 9 个模块化子目录并退役 7 个旧标量文件；放开编译器与 Lint 对 `<root>/std/src/` `trustValidatedUtf8Slice` 识别；消除 `stringify_value.zx` `ownership-conflict` 与 `canada.json` $O(N^2)$ 退化）；补齐 `extended_test.zig`、`test-standard-json-app` 及 `zray_bench`；`w501-stage1` `12.24 MB` / `STAGE1_SMOKE=PASS wall=11.14s`、`packages/test` 5 套件与 `compiler` 单测、`test:rules 53/53`、`zxc lint` 全绿。

## Next Queue

1. **推进 `SJ-5`（一致性与不退化量化验收，[方案](../../zx_simd_json_plan.md)）**：运行 `skills/simd-json-benchmark/scripts/run_bench.py --assert-no-regression` 扩展四方实测，跑通 448 份 `simdjson-data` 一致性测试与 `objdump -d` 零标量退化检查，并将 Tape（当前 `1.06/2.27` vs 目标 `>= 5.2/7.5 GB/s`）、`typed_shuffled`（`2.65` vs `>= 5.2`）、`JsonValue`（`1.96/0.73` vs `>= 2.9/1.3`）、`stringify`（`0.81/1.75` vs `>= 2.8`）与 `minify`（`4.50/7.17` vs `>= 12.5/26.0`）持续调优至 `SJ-5` 量化门槛。
2. **紧随 `SJ-5` 推进 `ST-1..12`（[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：依次推进第一批 `ST-1..6`（UTF/Base64/Hex、字节与 `LineMap`、`rapidhash`/SWAR 关键字、`fast_float`/`Dragonbox`、向量化随机数与运行时 FMV）、第二批 `ST-7..10`（Compaction 词法、`simdcsv`、Roaring 位图、`libdeflate`）与第三批 `ST-11..12`（Vectorscan 正则、`memcpy`/`memcmp` 尺寸分级降级），二、三批先独立纯 Zig 基准持平上游 C/C++ 再按完整子系统并入 RX/ZX。
3. 完成 `SJ` 与 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
