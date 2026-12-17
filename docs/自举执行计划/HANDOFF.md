# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w497-stage3/bin/zxc-bootstrap` (`12.05 MB`, `12,639,152 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `0a26c19adb058529858f9e10100e8d48c29a8917143cb8185cd6c735d99aac4d`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、生产 `.rx`/`.zx` 新增 `>= 3,000` 行提交与仅测改动相关模块原则。

## Latest Completed Wave

- [wave-499.md](waves/wave-499.md)：对照 [plan-499.md](plans/plan-499.md) 全链路落地 `SJ-2` 语言级 `Vec<T, N>` SIMD 向量类型、`std:simd` 硬件原语、LLVM/`-fno-llvm` 双模式结构化 `genz` 降级与纯 ZX 64B lookup4 UTF-8 校验试点（`CANADA=131.6 GB/s`、`GSOC=129.8 GB/s`、`TWITTER=59.8 GB/s`，`otool -tV` 证实 `tbl.16b`/`umaxv.16b` 零标量回退），全套测试、`x86_64_v3` 交叉编译、`-fno-llvm` 验证、`--diagnosis-gate` 与 `REPO_RULES` 全绿（维持 `w497-stage3` 固定 `stage0`）。

## Next Queue

1. **推进 `SJ-3`（预分配可写局部缓冲 + 可信 UTF-8 切片 + 纯 ZX Stage 1 扫描试点 + Tier 2 `stage0` 晋升）**：在 `genz/zx/uniqueness` 独占所有权保护下落地 `Array.withCapacity`/`Array.filled` 与原地写（`buf[i] = v` / `appendAssumeCapacity`），在 `packages/std` 内部受控提供前置 SIMD 校验可信 UTF-8 切片转换，实测 Stage 1 扫描 ZX 试点 `>= 11.0 GB/s`，并执行 Tier 2 三阶段不动点（`stage1 == stage2 == stage3 <= 13.00 MB`）晋升新 `stage0`。
2. **随后推进 `SJ-4`–`SJ-5`**：纯 RX/ZX 重写 `packages/std/src/json/` → `skills/simd-json-benchmark` 四方一致性与量化零退化验收。
3. 完成 `SJ` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
