# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w497-stage3/bin/zxc-bootstrap` (`12.05 MB`, `12,639,152 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `0a26c19adb058529858f9e10100e8d48c29a8917143cb8185cd6c735d99aac4d`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、生产 `.rx`/`.zx` 新增 `>= 3,000` 行提交与仅测改动相关模块原则。

## Latest Completed Wave

- [wave-498.md](waves/wave-498.md)：对照 [plan-498.md](plans/plan-498.md) 全链路落地 `SJ-1` 原生位运算（`&`/`|`/`^`/`~`/`<<`/`>>`）、回绕/饱和算术（`+%`/`-%`/`*%`/`-|`）、`.bitReverse`、`mulWide64`、`fromBits` 与 `readU32LeOrZero`/`readU64LeOrZero`，反汇编证实 1:1 ARM64 指令降级，纯 ZX SWAR/Eisel-Lemire `number` 试点逐位精确且全部定向测试（`386/386`、`35/35`）、`zxc lint`/`format`、`test:rules 49/49`、`--diagnosis-gate` 与 `REPO_RULES` 全绿（维持 `w497-stage3` 固定 `stage0`）。

## Next Queue

1. **继续推进 `SJ-2`（`Vec<T, N>` SIMD 向量语言能力 + `lookup4` UTF-8 试点 + 三阶段晋升 `stage0`）**：对齐 [packages/simd/README.md](../../packages/simd/README.md) 契约与 [zx_simd_json_plan.md](../../zx_simd_json_plan.md) §2.2，扩展 `core/type_table`、`compiler`、`genz`（结构化降级 ARM64 NEON / x86_64 AVX2 / `-fno-llvm` 标量回退）与 `lint`，以纯 ZX 64B SIMD UTF-8 校验试点实测 `>= 120 GB/s` 与 `objdump` 无标量回退。
2. **随后推进 `SJ-3`–`SJ-5`**：可写局部缓冲与可信 UTF-8 切片（+ `stage0` 晋升）→ 纯 RX/ZX 重写 `packages/std/src/json/` → `skills/simd-json-benchmark` 四方量化零退化验收。
3. 完成 `SJ` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
