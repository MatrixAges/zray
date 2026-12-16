# Wave 452: CB-1a 全仓自适应分区默认值与 N=4/8/12 冷态 A/B 实测

**结论**：完成 `[x] CB-1a`：完成 `N=4/8/12` 全冷对比实测，统一根与四包 `build.zig` 的 `defaultGeneratedPartitions` 默认开启原生分区构建（消除 `packages/{compiler,cli,test,pkgs}` 默认 `0` 单体 2.42 GB 重编）；经实测 `N=8` 体积 `13.22 MB` 超出 `13.00 MB` 上限且 `choose.zx` 溢流 4x 权重对 4 分区分布无变化，按实测门禁保持 `CAP=4` 并明确需待 `CB-1c` 压降单分区 ABI 体积后再上调至 `8/12`。

- **Smoke**: `bin=12.82 MB`, `wall=9.26s`, `max_rss=333MB`（沿用固定基线 `w450-stage3`，SHA-256 `4475d45a6869309bddfe0e3415c40807e3273cdc563081d59f9a9dbe3466bd22`）
- **Boot**: `boot_cold=113.04s / 1,130.5 MiB`（`N=4`, `12.82 MiB`）；对照 `N=8` `102.76s / 1,048.9 MiB / 13.22 MiB`（`+3.18%` 超 `13.00 MB` 门禁）；`N=12` `98.15s / 1,043.4 MiB / 13.77 MiB`（`+7.45%`）
- **Verify**: 零传 `-Dgenerated-partitions` 默认参数下 `packages/compiler` `test-rx`、`packages/cli` 构建、`packages/test`（`test-semantic-lint`, `test-standard-cli`, `test-rx-cli`, `test-state-runtime` `33/33`）全通，`test:rules 45/45`, `REPO_RULES=PASS`, `AUDIT=PASS`（`GATE=diagnosis`）

## 核心改动

- **全仓统一自适应分区默认值（`build.zig`、`packages/{compiler,cli,test,pkgs}/build.zig`）**：提取 `defaultGeneratedPartitions(target, optimize)`，`Debug` 默认 `64`、原生 `Safe/Small` 默认 `@min(@max(cpus, 4), 4)`、交叉编译保持 `0`；各子包直接构建不再意外退回单 TU 编译。
- **A/B 实测排错与回退（`packages/genz/src/analysis/partition/choose.zx`）**：隔离实测 `choose.zx` 4x 溢流惩罚对 4 分区 `.o` 区间（`1.64–2.87 MB`）零改善且墙钟 `113.68s` 略慢于 `113.04s`，立即撤销保持源码纯净；定位每增加 1 个分区增重 `~106 KB`，归档至 `CB-1c` 治理。
- **Diff**: `5` 个 `build.zig` 净增 `+33L`（`MAX_SINGLE=+11`），零 ZX/RX 源码改动，零工作区残留。
