# Wave 190 收口记录（Tier 1 · 根类型分片 `abi_00` 闭环隔离与 `types.zig` 瘦身 `94–96%`，全链路 `max_rss` 首次压破 `1 GiB`）

> 基线：`94a1848d0`（Wave 189 / `Phase B2` Part 16）· 固定 `stage0`：`.zig-cache/verification-tmp/w188-stage2/bin/zxc-bootstrap`（保留 `stage2c-clean-stage2`）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波代码改动（单一聚焦轨道：根可达 ABI 类型自封闭分片 `abi_00` 与根 `types.zig` 裁剪）

- **诊断发现**：[types.zig](../../../packages/compiler/build/parser.zig#L238-L240) 被 `compile exe zxc-bootstrap` 直接导入（含 `main` 与 `execution` 两个 ABI 命名空间，合计 `2.9 MB + 3.6 MB = 6.5 MB`、`27,468 + 34,484` 声明，跨 `63/64` 与 `12/64` 分片文件）；而根入口（`root.zig`、`public_*.zig`、`*_facade.zig`、`zxc_module_*.zig` 及 `native`/`layouts`/`ZxSlice`）传递闭包实际仅使用 **`1.6%`（`449 / 27,467` 声明、`101.3 KB`）**（`main`）与 **`0.6%`（`209 / 34,483` 声明、`75.8 KB`）**（`execution`）。
- **[root_files.zx](../../../packages/compiler/src/backends/zig/output/type_shards/root_files.zx)、[root_scope.zx](../../../packages/compiler/src/backends/zig/output/type_shards/root_scope.zx)、[buckets.zx](../../../packages/compiler/src/backends/zig/output/type_shards/buckets.zx)、[const.zx](../../../packages/compiler/src/backends/zig/output/type_shards/const.zx)、[model.zx](../../../packages/compiler/src/backends/zig/output/type_shards/model.zx)、[prepare.rx](../../../packages/compiler/src/backends/zig/output/type_shards/prepare.rx)、[run.rx](../../../packages/compiler/src/backends/zig/output/type_shards/run.rx)、[output.zig](../../../packages/compiler/src/backends/zig/output.zig)**：
    - 当 `partitions != 0` 且存在根目录 `root.zig` 时（精确豁免 `partitions == 0` 及无 `root.zig` 的 `test-types-sharding` 夹具），收集根层 `.zig` 源文件并用 `scope/read_files` + `scope/mark`（注入 `native`/`layouts`/`ZxSlice`）+ `scope/closure` 计算根传递闭包 `root_used`。
    - 在 `buckets.zx` 新增 `bucket 0` 专门收敛 `root_used` 闭包（其余非根类型哈希进 `1..64` 号桶），确保 `types/abi_00_*.zig` 对外零出边依赖。
- **[render/model.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/model.zx)、[render/root_facade.rx](../../../packages/compiler/src/backends/zig/output/type_shards/render/root_facade.rx)、[render/shard_aliases.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/shard_aliases.zx)、[replace_types.zx](../../../packages/compiler/src/backends/zig/output/type_shards/replace_types.zx)、[finish.rx](../../../packages/compiler/src/backends/zig/output/type_shards/finish.rx)**：
    - 将根可见精简门面写回 `types.zig`，把完整门面写为 `types_all.zig` 供 `1..64` 号分片互引（`abi_00_*.zig` 实测对 `types_all.zig` 引用计数为 **`0`**），彻底将根侧与 `build-exe` 中的 `14 MB+` 无关分片剥离出 `zxc-bootstrap` 编译期前端解析。

## 2. 端到端全冷实测、根 `types.zig` 削减与门禁结果

| 配置（空 `--cache-dir`，`-Doptimize=ReleaseSmall`） | 墙钟 (`real`) |            Wave 189 `max_rss` |                        Wave 190 `max_rss` |           峰值 RSS 净降幅 |
| :-------------------------------------------------- | ------------: | ----------------------------: | ----------------------------------------: | ------------------------: |
| `N=4`（`w190-stage2-p4`）                           |      `71.47s` | `1,200,472,064 B` (`1.20 GB`) | **`1,052,131,328 B`** (**`1,003.4 MiB`**) | **`-148.34 MB (-12.4%)`** |
| `N=8`（`w190-stage2-p8`）                           |      `59.39s` | `1,213,743,104 B` (`1.21 GB`) |   **`1,041,891,328 B`** (**`993.6 MiB`**) | **`-171.85 MB (-14.2%)`** |
| `N=12`（`w190-stage2-p12`）                         |  **`53.53s`** | `1,209,352,192 B` (`1.21 GB`) |   **`1,045,446,656 B`** (**`997.0 MiB`**) | **`-163.91 MB (-13.6%)`** |

- **根 `types.zig` 与 `abi_00` 自封闭实测**（`cold-w190-p4-cache`）：
    - `main/types.zig`：**`2.9 MB -> 170 KB`（-94.2%）**，`main/types/abi_00_31a73196d460d3.zig` = `349 KB`，`grep -c types_all.zig` = **`0`**；
    - `execution/types.zig`：**`3.6 MB -> 155 KB`（-95.8%）**，`execution/types/abi_00_29893eca6638fd.zig` = `339 KB`，`grep -c types_all.zig` = **`0`**。
- **`smoke_stage1.py`**：
    - `w190-stage1`：`wall=6.71s max_rss=238MB bin=11.88MB`（`STAGE1_SMOKE=PASS`）；
    - `w190-stage2-p4`：`wall=6.56s max_rss=228MB bin=11.88MB`（`STAGE1_SMOKE=PASS`）。
- **Tier 1 回归测试（以 `w190-stage2-p4` 为 `-Dstage0`）**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — **PASS**（`COMPILER_P4=PASS`）；
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=8` — **PASS**（`COMPILER_P8=PASS`）；
    - `packages/compiler` `zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=0` — **PASS**（`COMPILER_RX_P0=PASS`）；
    - `packages/cli` `zig build` + `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — **PASS**（`CLI_BUILD=PASS`、`CLI_TEST=PASS`）；
    - `packages/test` `zig build -j2 -Dgenerated-partitions=4 test-types-sharding` — **PASS**（`TYPES_SHARDING=PASS`）。
- **治理与规则门禁**：`audit_wave.py --diagnosis-gate --check-serve` 与 `check_repo_rules.py --files --base HEAD --check-serve` 全绿（详见后续汇报）。

## 3. 下一波高杠杆靶标（Wave 191）

1. **端到端冷 `zxc build` 提速（消除 `+4.17s / 78%` `.tar.xz` 首解延迟）**：本机已确认具备 `zstd` 与支持 `zstd` 的 `bsdtar 3.5.3`（且标准库 `packages/std/src/zlib/zstd/` 已实现解码）。将非 Windows/嵌入式解包路径升级支持极速冷解包（`tar.zst` / 缓存转存或直解，保留 `.tar.xz` 兼容回退），直击冷 `zxc build calc.zx` 墙钟 **`6.23s -> ~1.5–2.2s`**。
2. **继续削减 `compile exe zxc-bootstrap`（当前剩余 `17s` / `~993 MiB`）与 `1,075` 共享模块（`11.43 MB`）重复编译**（如将 `main`/`execution` 共享模块拆出为可缓存静态 `.o`，及按静态模块拆出 `.io` / `zxc_bootstrap` 前后端胶水）。
