# Wave 188 收口记录（Tier 2 · 端到端 `zray -> bin` 冷态双线再突破：流式 `tar` 解包、DFS 字节均衡分区、根签名收敛与 `pack_sources` UAF 修复）

> 基线：`978673507`（Wave 187 / `Phase B2` Part 14）· 刷新后固定 `stage0`：`.zig-cache/verification-tmp/w188-stage2/bin/zxc-bootstrap`（`11.88 MB`，SHA-256 `b32a1eaf4f74cf09e7b1f970fc5381aa927dfbc1485ed6b7c1719ba0a03e0ae4`；保留 `stage2c-clean-stage2`）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波代码改动（2 条正交主线，直击端到端 `zray -> bin` 冷构建总耗时与峰值 RSS）

### 轨道 1：`zxc build` 用户程序冷构建 `.tar.xz` 流式 `tar` 解包（冷 RSS `-3.4x` vs Wave 186）

- **[toolchain.zig](../../../packages/cli/src/cli/toolchain.zig)**（`xz`、`extractXzWithTar`）：在非 Windows 平台且嵌入式 `.xz` 载荷 `>= 1 MiB` 时新增 `extractXzWithTar`，通过 `std.process.spawn` 流式写入 `tar -xJf - -C <directory_path>` 并保留向 `std.compress.xz.Decompress` + `std.tar.extract` 的完整回退。彻底规避 Zig 0.17.1 `std.compress.xz.Decompress.readIndirect` 对整块 ~550 MB 固实解压缓冲的整块内存分配。

### 轨道 2：`bin/zxc-bootstrap` DFS 字节均衡 `N=4` 分区、根 `signatures.zig` 瘦身与 `pack_sources` UAF 修复

- **[owners.zx](../../../packages/compiler/src/backends/zig/partition/layout/owners.zx)、[model.zx](../../../packages/compiler/src/backends/zig/partition/layout/model.zx)、[roots.zx](../../../packages/compiler/src/backends/zig/partition/layout/roots.zx)、[root.zx](../../../packages/compiler/src/backends/zig/partition/layout/root.zx)、[plan.rx](../../../packages/compiler/src/backends/zig/partition/layout/plan.rx)**：
    - 将原先导致 200 倍倾斜的两段目录前缀哈希方案替换为基于可达字节权重与入口依赖序的 DFS 前序均衡切分（启用 `seed: true` 并将分区结果直接落地，移除 `plan.rx` 中冗余的 `genz/partition_groups` 调用）；
    - 通过按桶构造扁平 `members` 列表规避 `u32[][]` 索引 `.push` 触发的全局 `ValueList(ValueList(u32))` 布局升级与 `BasisWorkflow` 内存风暴。
- **[library.zig](../../../packages/compiler/src/backends/zig/library.zig)**（`options.signatures`）：构建 `variants_by_name`、`multi_import`（`callee_variants > 1`）与 `copied_by_name`（含内联与单变体叶子拷贝模块），沿 `copied_by_name` 广度扩展 `root_imported` 并剥离 `.zig` 后缀为 `root_decl_names`，将根 `signatures.zig` 体积由全量扇出收敛至 `21 KB`（`main`）/ `2.1 KB`（`execution`），同时按各分区实际引用保留分区 `signatures.zig`。
- **[modules.zig](../../../packages/compiler/src/backends/zig/modules.zig)**（`Sources.Frame.commit`）：修复 `cache.pack_sources == true` 时同一批 128 单元内重复模块（`step.reuse == true`）引用临时 worker arena（会在批末 `arenas.reset(128 << 10)` 时被 `page_allocator` 解除映射）导致的悬垂指针 SIGSEGV，改为直接读取已写入 slab/cache 的 `cache.entries.getPtr(found.name).?.source`。

## 2. 端到端 `zray -> bin` 全冷实测、3 阶段 Fixpoint、测试与门禁结果

| 端到端冷构建目标（`-Doptimize=ReleaseSmall`）                                |               Wave 186 (`50c981b48`) |       Wave 187 (`978673507`) |                                                                                                                      Wave 188 实测 |                           变化（Wave 188 vs 186） |
| :--------------------------------------------------------------------------- | -----------------------------------: | ---------------------------: | ---------------------------------------------------------------------------------------------------------------------------------: | ------------------------------------------------: |
| 编译器自举 `bin/zxc-bootstrap`（空 `--cache-dir`，`partitions=4`）           |   `102.73s–105.93s` / `3.58–3.64 GB` |         `87.58s` / `1.49 GB` | **`71.23s`** / **`1.20 GB`** (`1,200,472,064 B`) (`w188-stage2`)；**`71.61s`** / **`1.20 GB`** (`1,199,931,392 B`) (`w188-stage3`) | **`-31.1s to -34.7s` 墙钟**，**`-3.0x` 峰值 RSS** |
| 用户程序 10 行 `zxc build calc.zx --no-cache --optimize small --out app_bin` | `7.71s–7.75s` / `1,132 MB (1.05 GB)` | `7.60s` / `669 MB (638 MiB)` |                 **`5.63s`** / **`330.0 MB (314.7 MiB)`**（`zxc` footprint `58.3 MiB`，`./app_bin '{"a":2,"b":3}'` -> `{"sum":5}`） | **`-2.08s to -2.12s` 墙钟**，**`-3.4x` 峰值 RSS** |

- **3 阶段逐字节 Fixpoint 与 6/6 清单Parity**：
    - `sha256(w188-stage2) == sha256(w188-stage3) == b32a1eaf4f74cf09e7b1f970fc5381aa927dfbc1485ed6b7c1719ba0a03e0ae4`（零字节差异）。
    - `smoke_stage1.py`：
        - `w188-stage1`：`wall=6.48s max_rss=353MB bin=11.42MB`（`STAGE1_SMOKE=PASS`）；
        - `w188-stage2`：**`wall=5.87s max_rss=233MB bin=11.88MB`（`STAGE1_SMOKE=PASS`）**。
    - **6/6 清单确定性字节零差异（`w188-stage2`）**：`collections`（77 文件）、`execution`（3,900 文件）、`growth`（130 文件）、`host`（228 文件）、`io`（216 文件）、`main`（3,805 文件）全部 `PARITY_OK`（`ALL_6_MANIFESTS_PARITY=PASS`）。
    - **`N=4` 分区字节均衡实测**：
        - `main`（root `signatures.zig = 21 KB`）：`part_0: 9.53 MB (1,021 文件)`、`part_1: 9.98 MB (1,211 文件)`、`part_2: 9.67 MB (1,064 文件)`、`part_3: 9.85 MB (1,022 文件)`；
        - `execution`（root `signatures.zig = 2.1 KB`）：`part_0: 10.01 MB (1,134 文件)`、`part_1: 10.14 MB (901 文件)`、`part_2: 10.34 MB (1,067 文件)`、`part_3: 10.58 MB (1,252 文件)`。
- **全量 Tier 2 回归测试矩阵（以 `w188-stage2` 为 `-Dstage0`）**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — **PASS**。
    - `packages/compiler` `zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=0` — **PASS**。
    - `packages/cli` `zig build` + `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — **PASS**。
    - `packages/test` Batch A（`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-module-graphs` at `-j2`）— **PASS**（`BATCH_A=PASS`）。
    - `packages/test` Batch B（`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts`、`test-types-sharding` at `-j2`）— **PASS**（`BATCH_B=PASS`）。
    - 注：`test-toolchain`（`packages/test/tests/toolchain/standalone_test.ts`）中 `embedded index without installation neighbors` 与 `cold cache builds and runs an application` 均通过（`PATH: ''` 时正确回退到内置 `xz` 解压），仅在 L56-58 预设 `cache/toolchains/<digest>` 与 Wave 111（`9f8a8c8974`）改动后 [locations.zx](../../../packages/cli/src/cli/toolchain/workflow/locations.zx#L26-L30) 实际落盘路径 `cache/toolchains/zig/<digest>` 存在既有基线测试路径错位，留待独立清理项处理。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**；
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波高杠杆靶标（Wave 189）

1. **`N=8` 均衡分区解锁（探测实测冷 RSS `~632 MiB`）**：此前 `-Dgenerated-partitions=8` 试测阶段冷构建峰值 RSS 已跌至 **`662,405,120 B`（`631.7 MiB`）**（再降 **-48%**），仅受阻于既有遗漏：跨分区调用 `callThread` 时目标函数签名未纳入 `file.variants` / `functionSignatureDeclarations` 导致 `has no member named 'callThread'`。补齐 `callThread` 跨分区签名导出即可安全切入 `N=8`。
2. **消除 `main` 与 `execution` `1,075` 共享模块（`11.43 MB`）重复编译**与进一步削减 `compile exe zxc-bootstrap`（`~17s / ~1 GB`）及 `types.zig`/`types/`（`9.06 MB` + `11.52 MB`）。
3. **继续压缩 `zxc build calc.zx` 冷构建剩余 `5.63s / 314.7 MiB`**（拆解首次冷构建中下游 `zig build-exe` `compiler_rt` 峰值 vs `.tar.xz` `tar` 管道开销）。
