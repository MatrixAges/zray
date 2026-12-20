# Wave 538: `genz` Hot-Path Optimization (`has_atomic`, `eligible_non_atomic`, Zero-Alloc `qualify`)

结论：**PASS** — 在 A/B 实测否决 1024B 跨分区复制上限（`+182.5 KB` / `+200ms emit`）并还原 `std:cli`（构建 `packages/cli` 必需）后，保留纯 ZX 热路径优化，稳态 `emit` 降 **`-250ms`**、`wall` 降 **`-0.27s`**，晋升三阶段逐字节不动点 `w538-stage3`。

- **指标**：`stage0=w538-stage3` (`12.80 MB`, `13,422,016 B`, `-16 B` vs `w537-stage3`, 余 `0.20 MB` / `13.00 MB`) · SHA-256 `df626c5e9f60a13c16e7fcba3369088808907317dab8a73b992e5e9010e03d89` (`stage1 == stage2 == stage3`) · 隔离 `smoke_stage1.py` 4/4 PASS：`11.56s/420MB` (`emit 7014ms`)、`11.17s/420MB` (`7058ms`)、`11.13s/419MB` (`6997ms`)、`11.15s/418MB` (`7020ms`) · 隔离全冷 `copy_bytes.rx --no-cache`：`15.58s` / `421.5 MB` RSS / `518.0 KB`（`4.05s user / 3.71s sys`）· 只读 `-Dgenerated-partitions=2` 探针：`12.30 MB`（`12,892,592 B`, **`-0.50 MB`**）, 稳态 `11.13s / 418 MB`（冷抖动 `12.34s`）· `unref=0` (`manifests=7, all=13396, reachable=13864, exports=11374`) · `REPO_RULES=PASS` · `format.mjs --check` PASS · `AUDIT=PASS` (`--diagnosis-gate`, `SEED_NET=+0`)
- **验证**：`compiler` (`test ReleaseSmall`) / `pkgs` (`ReleaseSmall`) / `cli` (`install test ReleaseSafe -j2`) · `test-fs2b` / `test-fs2c` / `test-fs2d` / `test-ownership-contracts` / `test-ergonomics` / `test-toolchain` (8/8) / `test-standard-cli` · `test-standard-resources` (`ReleaseSmall -j1`, stdio 50/50, HTTP 70/70; 首跑冷缓存超 900s，热缓存 4m50s 退出 0) 全绿。
- **核心改动**：
    - `packages/genz/src/analysis/types/has_atomic.zx`：先做 O(1) 根节点 `Kind` 短路（`Atomic => true`，非容器 `=> false`），再以 16B SIMD `bytes.indexOfScalar(types.kinds, 0, kind_atomic)` 替代全表 `.some(...)`。
    - `packages/genz/src/analysis/state/borrowing/{eligible_non_atomic.zx,eligible_input.zx}` + `packages/genz/src/analysis/invocation/execution/policy.zx`：消除每次调用表达式对 `hasAtomic` 的双倍扫描（保留 `eligible_input.zx` 原接口）。
    - `packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx`：改为标量当前项 + 惰性空溢出栈实现零分配快速路径（保持完全一致的 LIFO DFS 访问顺序，436L -> 406L）。
- **Plan**：[plan-538.md](../plans/plan-538.md) · **Diff**：4 modified + 1 new (`eligible_non_atomic.zx`) + `plan-538.md` + `wave-538.md` (`FILES_ZIG=0`, `EFF_RX_ZX=-4`)。
