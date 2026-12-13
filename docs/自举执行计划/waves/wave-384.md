# Wave 384: 全冷三阶段固定点晋升（w384-stage3）与 S2 第一波收口

**结论**：修复 `generate_types.zig` `--standard-abi` 跳过纯内建原语模块 `std:state` 及 `cli/watch.zig` 错用 scratch arena 生命周期问题后，完成 `S0–S2 + S2-多Root` 全冷三阶段位一致固定点晋升（`w384-stage3`）、`calc.zx` 端到端基准与全量 Tier 2 矩阵回归，为下一波全仓迁向 `use*` hooks 提供可信引导器。

- **Smoke**: `bin=12.75 MB`, `wall=8.14s`（3 轮 `8.14–8.16s`, Tier 1 复测 `8.10s`）, `max_rss=274MB`（`274–275MB`）
- **Boot**: `boot_cold=109.77s / 1095.9 MiB`（`w384-stage3`, `13,374,192 B`, SHA-256 `ca1d2ddf06dc291bab9ad101ba5a5844671a45b0995828c3c4dcea4c88e9617c`, 热重编 `0.40s / 45.7 MiB`）
- **Calc**: `cold=2.64s / 311.0 MiB`, `b1=1.35s / 309.6 MiB`（`1.35–1.36s`), `hot=0.64s / 163.7 MiB`, `calc_bin=166,248 B`（stdout `42`）
- **Verify**: `Tier 2 PASS`（`STAGE2_EQ_STAGE3=PASS`, 6-manifest `12,767` `.zig` 文件 `0` 差异, `Tier 1 12/12`, `Batch 1+2 26/26`, `test-state 74/74`, `runtime_e2e 17/17`, `unref 0/0`, `compiler/cli` 单测与 8 包 `src lint` 全过）

## 核心改动

- **`--standard-abi` 跳过纯内建 `std:state`**：`packages/compiler/build/generate_types.zig`（`+1L`）在合成 `standard.zx` 时跳过仅含编译器内建声明、无原生 Zig ABI 导出的 `std:state`，消除新 `stage0` 下 `cli`/`pkgs` 构建 `--standard-abi` 失败；同步勾选 `[x] S2`。
- **`watch.zig` 修复 Store 长期 Arena 生命周期**：`packages/cli/src/cli/watch.zig`（`+1/-1L`）将 `stores.arena` 从每轮 `.Delay`/`.Release` 复用清空的 `arena` 改回长生命周期 `settings_memory`，修复新多 Slice `RootCell` 生成物下 `zxc watch` 错误恢复阶段的 `SIGSEGV`。
- **三阶段固定点与缓存收口**：`w384-stage1`（`113.57s / 1107.8 MiB`）→ `w384-stage2`（`107.87s / 1098.8 MiB`）→ `w384-stage3`（`109.77s / 1095.9 MiB`）三位同值，`main/execution/io/host/cli/pkgs`（`5,397 / 4,742 / 217 / 228 / 1,949 / 234` 文件）逐字节零差异；清理旧 `w350-stage3` 与过程缓存释放 `5.37 GiB`。
- **Diff**：生产 `.zig` 共 `+2/-1 NET=+1L`（`generate_types.zig +1`, `watch.zig +0`, `MAX_SINGLE=+1`）；其余为 `.cleanup-keep` 与本波规划/台账文档。
