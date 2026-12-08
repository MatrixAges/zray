# Wave 187 收口记录（Tier 1 · 端到端 `zray -> bin` 冷 RSS 2.4x 突破：`execution` 分区拆出、`cli` 解包止漏与 `partitions=0` 兼容）

> 基线：`50c981b48`（Wave 186 / `Phase B2` Part 13）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波代码改动（2 条正交主线，直击端到端 `zray -> bin` 峰值 RSS 与墙钟）

### 轨道 1：`zxc build` 用户程序冷构建 `.tar.xz`/`gzip` 解包 Arena 止漏

- **[toolchain.zig](../../../packages/cli/src/cli/toolchain.zig)**（`extractArchive`）：将 `xz()` 与 `gzip()` 解包分配器从不释放的临时 `scratch` `ArenaAllocator` 切换为 `std.heap.smp_allocator`，消除冷首次解包工具链期间约 `441 MiB` 滞留内存峰值。

### 轨道 2：`bin/zxc-bootstrap` `execution` 分区拆出 + `io` 隔离 + 零 `@ptrCast` 宿主回调

- **[entries.zig](../../../packages/compiler/build/entries.zig) & [parser.zig](../../../packages/compiler/build/parser.zig)**：新增未分区 `.io` 集合，承接仅有的 2 个 `requires_io = true` 入口（`generation_request`、`publish_verification_proof`），保证 Zig `std.Io.VTable` 按编译单元分配的 `anyerror` 错误整数编码不跨分区错配；将其余 5 个纯计算 `execution` 入口（`3,828` 文件 / `40.46 MB`）按 `generated-partitions` 独立编译缓存为 `execution_objects/zxc_partition_0..3.o`。
- **[bridge.zig](../../../packages/compiler/build/partition/bridge.zig)、[execution_part_bridge.zig](../../../packages/compiler/build/partition/execution_part_bridge.zig)、[execution_bridge.zig](../../../packages/compiler/build/partition/execution_bridge.zig)、[execution_host.zig](../../../packages/compiler/build/partition/execution_host.zig)、[execution_host_noop.zig](../../../packages/compiler/build/partition/execution_host_noop.zig)**：新增泛型 `Scoped(prefix, owns_panic)` 分区桥接与零 `@ptrCast`、零 `anyopaque` 的强类型间接 C-ABI 宿主回调表 `Hooks`（承载 `publishAstRows`、`readAstProjectionRows`、`readAstAddressRows`、`convertStateValue`、`materializeType`）。
- **[compiler.zig](../../../packages/compiler/build/compiler.zig)、[build.zig](../../../packages/compiler/build.zig)、[render.zig](../../../packages/genz/src/zx/render.zig)、[execution_hooks.zig](../../../packages/genz/src/zx/execution_hooks.zig)**：将 `execution_host_bridge` 接入 `genz`，在 `initializeWorkspace` 注册 5 项宿主函数；`bootstrap_tool` 改连 `io` 入口 ABI（`generation_execution_abi` / `generation_host`）。
- **[checksum.zx](../../../packages/compiler/src/inputs/snapshot/envelope/checksum.zx) & [standard_types.zig](../../../packages/compiler/build/standard_types.zig)**（`partitions == 0` 兼容修复）：将 `.io` 内唯一的 `std:crypto/blake3` 调用方 `checksum.zx` 替换为无 `Blake3State` 的 `bytes.fromText(encoding.encodeHex(crypto.blake3(in)))`，并将 `standard_types.zig` 的 `@"std:crypto/blake3"` 统一回切至 `execution.native.@"std:crypto/blake3"`，彻底消除 `-Dgenerated-partitions=0` 单体编译时 `.io` 与 `.execution` 的 `Blake3State` 类型冲突。

## 2. 端到端 `zray -> bin` 全冷实测、测试与门禁结果

| 端到端冷构建目标（`-Doptimize=ReleaseSmall`）                                       |               Wave 186 (`50c981b48`) |                                              Wave 187 实测 |                                        变化（Wave 187 vs 186） |
| :---------------------------------------------------------------------------------- | -----------------------------------: | ---------------------------------------------------------: | -------------------------------------------------------------: |
| 编译器自举 `bin/zxc-bootstrap`（空 `--cache-dir`，`partitions=4`，`--summary all`） |   `102.73s–105.93s` / `3.58–3.64 GB` |          **`87.58s`** / **`1.49 GB`**（`1,602,437,120 B`） | **`-2.15 GB / -2.4x` 峰值 RSS**，**`-15.15s to -18.35s` 墙钟** |
| 其中 `compile exe zxc-bootstrap small native` 单步                                  |                   `~1m / MaxRSS: 3G` |                                     **`17s / MaxRSS: 1G`** |                        单体编译耗时 **-71%**，RSS **3G -> 1G** |
| 用户程序 10 行 `zxc build calc.zx --no-cache --optimize small`                      | `7.71s–7.75s` / `1,132 MB (1.05 GB)` | **`7.60s`** / **`669 MB (638 MiB)`**（footprint `662 MB`） |       **`-441 MiB (-40.9%)` 峰值 RSS**（`./app_bin` 校验通过） |

- **`smoke_stage1.py`**：
    - `checksum.zx` 修复后增量 `w187-verify-stage1` 实测：**`wall=6.57s max_rss=357MB bin=11.44MB`（`STAGE1_SMOKE=PASS`）**。
    - 之前 `w187-stage2` 实测：`6.51s / 229 MB / 11.66 MB`，并完成 `main`/`execution` 2 阶段零字节差异与全 6 清单（`main`、`execution 6.73s / 480.8 MB`、`io 0.35s / 100.9 MB`、`host 0.28s`、`collections 0.14s`、`growth 0.20s`）。
- **回归测试矩阵（修复 `checksum.zx` 并复原 `packages/test/build.zig` 后全量复跑）**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — PASS。
    - `packages/compiler` `zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=0` — PASS（验证 `partitions=0` 兼容）。
    - `packages/cli` `zig build` + `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — PASS。
    - `packages/test` Batch A（`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-module-graphs` at `-j2`）& Batch B（`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts` at `-j2`）— 全部 PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +343 -68 NET=+275`、`SEED_NET +0`、`EFF_RX_ZX +0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波高杠杆诊断发现（Wave 188 主攻靶标）

1. **`owners.zx` 严重分区倾斜（`main` 200 倍倾斜，`execution` 甚至空出 `part_3`）**：
    - `main`：`part_0: 2,158 文件 (20.68 MB)`、`part_1: 1,549 文件 (16.79 MB)`、`part_2: 287 文件 (2.06 MB)`、`part_3: 9 文件 (0.11 MB)`；
    - `execution`：`part_0: 1,126 文件 (13.64 MB)`、`part_1: 1,948 文件 (18.11 MB)`、`part_2: 1,032 文件 (8.58 MB)`、`part_3: 0 文件 (0.00 MB)`。
    - 修复 [owners.zx](../../../packages/compiler/src/backends/zig/partition/layout/owners.zx) 两段目录前缀哈希冲突（配合测试 8/12 均衡分区）有望同时腰斩 `partition-objects`（`24s`）/ `execution-partition-objects`（`28s`）墙钟与单进程 Zig 编译峰值 RSS（`1.49 GB -> ~500–700 MB`）。
2. **`main` 与 `execution` 重复编译 `1,075` 个共享模块（`11.43 MB`）及 `types.zig`/`types/`（`9.06 MB` + `11.52 MB`）**：需进一步合并共享对象与压缩声明扇出。
3. **`zxc build` 用户程序冷态 `7.60s / 638 MB` vs 热工具链 `--no-cache` `0.97s / 260 MB`**：下波收口前先拆分 `.tar.xz` 首次解包 vs `ZIG_GLOBAL_CACHE_DIR` `compiler_rt` 首次编译开销，直击剩余 `6.6s / 378 MB`。
