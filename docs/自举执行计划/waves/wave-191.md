# Wave 191 收口记录（Tier 1 · `type_shards` 淘汰 `types_all.zig` 稳定引用指针与 `.tar.zst` 工具链极速冷构建）

> 基线：`baca58033`（Wave 190 / `Phase B2` Part 17）· 固定 `stage0`：`.zig-cache/verification-tmp/w188-stage2/bin/zxc-bootstrap`（保留 `stage2c-clean-stage2`）· 双正交轨道 · 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波代码改动（2 条正交 `Phase B2` 端到端 `zray -> bin` 优化轨道）

1. **轨道 1（`packages/compiler/src/backends/zig/output/type_shards/`）—— 生成端 `types_ref/b_<hex>.zig` 1 行稳定分片指针替代 `types_all.zig`（`~6.8 MB`）**：
    - 修改 [const.zx](../../../packages/compiler/src/backends/zig/output/type_shards/const.zx)、[render/model.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/model.zx)、[render/aliases.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/aliases.zx)、[render/shard_aliases.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/shard_aliases.zx)、[render/facade_aliases.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/facade_aliases.zx)、[replace_types.zx](../../../packages/compiler/src/backends/zig/output/type_shards/replace_types.zx)、[finish.rx](../../../packages/compiler/src/backends/zig/output/type_shards/finish.rx)，并新增 [render/ref_files.rx](../../../packages/compiler/src/backends/zig/output/type_shards/render/ref_files.rx)、[render/ref_step.rx](../../../packages/compiler/src/backends/zig/output/type_shards/render/ref_step.rx)、[render/ref_initialize.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/ref_initialize.zx)、[render/ref_alias.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/ref_alias.zx)、[render/record_ref.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/record_ref.zx)。
    - 为 `types/abi_<hex>_<hash>.zig` 生成 65 份独立 1 行指针文件 `types_ref/b_<hex>.zig`（`pub const shard = @import("../types/abi_<hex>_<hash>.zig");`），非根分片跨桶符号通过 `genz` AST 构造 `((@import("../types_ref/b_<target_hex>.zig")).shard).<sym>` 直引目标桶（完全不依赖对方内容哈希），彻底取消分区模式下 `types_all.zig`（`main` `3.0 MB` + `execution` `3.8 MB`）的生成与落盘，并继续保证 `types/abi_00_*.zig` 对外零出边及 `test-types-sharding` 完全兼容。
2. **轨道 2（`packages/cli/build/toolchain/pack.zig`、`packages/cli/src/cli/toolchain.zig`）—— `.tar.zst` 编译期重打包 + 流式解包提速 `zxc build`**：
    - [pack.zig](../../../packages/cli/build/toolchain/pack.zig) 在 `archive_source.prepare` 校验上游官方 `.tar.xz` `archive_sha256` 不变的前提下，于非 Windows 构建时通过 `std.compress.xz.Decompress` 流式喂入 `zstd -T0 -12` 重打包为 `.tar.zst`（`54.0 MB -> 71.31 MB`，保留 `resources.json` `.zig_format = .xz` 协议并将 `zig_digest` 同步更新为重打包 SHA-256；若本机无 `zstd` 则无感回退保留 `.tar.xz`）。
    - [toolchain.zig](../../../packages/cli/src/cli/toolchain.zig) 在 `xz()` 首字节检测 zstd 魔数 `\x28\xb5\x2f\xfd`：非 Windows 有 `zstd` 可用时优先通过 `tar --zstd -xf - -C <dir>` 极速流式解压（微基准 `1.44s real / 0.27s user / 9.2 MB RSS`），无 `PATH`/`tar` 时安全回退到 Zig `0.17.1` 原生 `std.compress.zstd.Decompress`（使用 `2 * default_window_len = 16 MiB` 滑动窗口缓冲避免每 128 KiB 触发 8 MiB `@memmove` `rebase` 抖动），同时完整保留 `.tar.xz` 回退链。

## 2. 端到端全冷实测与回归验证

1. **端到端全冷用户构建 `zxc build calc.zx --mode app --no-cache --optimize small --out calc_bin`**（全空 `ZXC_CACHE_DIR` + 全空 `ZIG_GLOBAL_CACHE_DIR`，`calc_bin '{"a":19,"b":23}'` 输出 `42`）：
    - **常规 `PATH`（命中 `tar --zstd`）**：**`4.15s real`**（`1.91s user` / `1.61s sys`）/ **`312.9 MiB`** max RSS（`328,105,984 B`，`zxc` 峰值 footprint `78.4 MB`）；较 Wave 188（`5.63s–6.23s / 330.0 MB`）**再降 `-1.48s to -2.08s`（-26% to -33%）**，较 Wave 186 基线（`7.71–7.75s / 1,132 MB`）累计 **-1.87x 耗时 / -3.6x RSS**！
    - **`PATH=""` 隔离模式（纯 Zig `std.compress.zstd.Decompress` 16 MiB 缓冲，验证苹果 macOS `bsdtar` 缺失 `$PATH` 下的 `zstd` 二进制）**：从 `8.125 MiB` 缓冲的 `48.96s` 降至 **`34.85s real / 313.8 MiB`（`329,023,488 B`）**，输出 `42`，峰值 RSS 较旧 `std.compress.xz.Decompress`（`>550 MB`）低 `220+ MB` 且远在 `standalone_test.ts` `180s` 超时内。
2. **端到端全冷编译器自举 `bin/zxc-bootstrap` 与产物结构**（空 `--cache-dir`，`-Doptimize=ReleaseSmall`，以本波 `stage1` 为 `-Dstage0`）：
    - 产物核查（`--partitions 4`）：`types_all.zig` 不存在；生成 `65` 份 `types_ref/b_*.zig`；`abi_00_*.zig`（`357.5 KB`）`types_all.zig` 引用 = `0`；`abi_01_*.zig`（`110.7 KB`）含 `513` 条 `../types_ref/b_*.zig` 引用、`0` 条 `types_all.zig`。
    - `N=4`：**`71.41s real` / `977.3 MiB`**（`1,024,802,816 B`，较 Wave 190 `1,003.4 MiB` **再降 `-26.1 MiB`**）；
    - `N=8`：**`59.64s real` / `994.8 MiB`**（`1,043,169,280 B`，与 W190 `59.39s / 993.6 MiB` 持平）；
    - `N=12`：**`54.03s real` / `997.5 MiB`**（`1,045,987,328 B`，与 W190 `53.53s / 997.0 MiB` 持平；同时证实 Zig 对未直接引用的大门面延迟解析，`N=8/12` `compile exe zxc-bootstrap` 单体本身仍占 `~994 MiB / 17s` 为主瓶颈）。
    - `smoke_stage1.py`：**`wall=6.61s max_rss=234MB bin=11.89MB`**（`STAGE1_SMOKE=PASS`）。
3. **测试与治理门禁**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=<stage1>` — **PASS**；
    - `packages/compiler` `zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=0 -Dstage0=<stage1>` — **PASS**；
    - `packages/test` `zig build test-types-sharding -j2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=<stage1>` — **PASS**；
    - `packages/cli` `zig build` + `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w188-stage2` — **PASS**（验证 `zig.archive` 魔数 `28b52ffd`、`71.31 MB`）；
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve` — **`AUDIT=PASS`**（`ptrCast=+0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`unref=0`）；
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve` — **`REPO_RULES=PASS`**。
