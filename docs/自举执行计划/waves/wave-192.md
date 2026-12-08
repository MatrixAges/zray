# Wave 192 收口记录（Tier 2 里程碑 · `collections`/`growth` 并入 `main` 清单 + ARM64 硬件 SHA-256 + 固定引导器刷新）

> 基线：`138cd7792`（Wave 191 / `Phase B2` Part 18）· 新固定 `stage0`：`.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap`（`11.86 MB` / `12,438,544 B`，SHA-256 `5379a359b8b2822d7aa6ca07387c9684d5bbe4d5779138c8c8d85a06c2576a37`，保留 `stage2c-clean-stage2`）· 双正交轨道 · `PROD_ZIG NET=-12`、`ptrCast=-1` · 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波代码改动（Tier 2 里程碑 · 2 条正交 `Phase B2` 轨道）

1. **轨道 1（[packages/std/src/crypto/sha256.zig](../../../packages/std/src/crypto/sha256.zig)、[packages/test/tests/standard/resources/crypto_test.zig](../../../packages/test/tests/standard/resources/crypto_test.zig)）—— ARM64 硬件 SHA2 向量消息加载与去 `@ptrCast`**：
    - 将 `Sha256` 加速门控由仅 `x86_64` 扩展至 `aarch64`（`.sha2` + `.stage2_llvm`），使用 `@byteSwap(@as(Words, @bitCast(input[16 * index ..][0..16].*)))` 替代原 `@ptrCast` 指针强转（全仓 **`ptrCast = -1`**），并接入 `sha256su0.4s`/`sha256su1.4s`/`sha256h.4s`/`sha256h2.4s` 硬件轮函数。
    - 在 `packages/test/tests/standard/resources/crypto_test.zig` 补齐 `""` / `"abc"` / `63/64/65B` / `4096B` 与多段流式 `sha256Parts` 逐字节校验，微基准 `-OReleaseSmall` 对 `71.31 MB` `zig.archive` 仅 SHA-256 计算 **`45 ms`**（整程含读盘 `0.359s`）。
2. **轨道 2（[packages/compiler/build/entries.zig](../../../packages/compiler/build/entries.zig)、[packages/compiler/build/parser.zig](../../../packages/compiler/build/parser.zig)）—— 吸收 `collections` 与 `growth` 清单入分区 `main`（`6 -> 4` 清单）**：
    - 将原未分区的 `collections`（`members_facade`、`77` 产出文件）与 `growth`（`auxiliary_facade`、`requests_facade`、`130` 产出文件）3 个无状态纯计算入口并入已分区的 `main` 清单（`entries.zig` `.path =` 净增减为 `0`），移除独立 `collections`/`growth` 编译清单调度、`types.zig` ABI 与 `parser.zig`/`shared()`/`modules()` 分支。

## 2. Tier 2 三阶段逐比特不动点、全冷基准与全矩阵验证

1. **三阶段清缓存逐比特不动点与 4/4 清单等价**：
    - `w192-stage1`（干净 `smoke_stage1.py`）：`wall=5.96s max_rss=240MB bin=11.86MB`（`STAGE1_SMOKE=PASS`）。
    - `w192-stage2`（空 `--cache-dir`，`N=4` `-Doptimize=ReleaseSmall`）：**`70.78s real` / `1,022,689,280 B` (`975.3 MiB`)**（其中 `compile exe zxc-bootstrap` `16s / MaxRSS: 1G`，SHA-256 `5379a359b8b2822d7aa6ca07387c9684d5bbe4d5779138c8c8d85a06c2576a37`，`12,438,544 B`）。
    - `w192-stage3`（以 `w192-stage2` 空 `--cache-dir` 自举）：`71.23s real` / `1,022,394,368 B` (`975.0 MiB`)，**SHA-256 逐比特一致（`BITWISE_FIXPOINT=EXACT`）**。
    - **4/4 清单逐文件零差异**（`w192-stage2` vs `w192-stage3`）：`main.json` `4,592` 文件、`execution.json` `4,515` 文件、`io.json` `280` 文件、`host.json` `292` 文件，`diffs=0`（合计 `9,679` 文件）。
2. **`smoke_stage1.py` 3 轮与不同分区数全冷 `bin/zxc-bootstrap` 对照**（以 `w192-stage2` 为 `-Dstage0`）：
    - `smoke_stage1.py` 3 轮：**`5.57s / 236 MB`**、**`5.60s / 236 MB`**、**`5.56s / 237 MB`**（均 `11.86 MB`，较 Wave 191 `6.61s` **提速 `-1.05s` / `-15.9%`**）。
    - `N=4`：**`70.78s real` / `975.3 MiB`**（较 W191 `71.41s / 977.3 MiB` `-0.63s / -2.0 MiB`）；
    - `N=8`：**`58.96s real` / `958.2 MiB`**（`1,004,781,568 B`，较 W191 `59.64s / 994.8 MiB` **`-0.68s / -36.6 MiB`**）；
    - `N=12`：**`54.65s real` / `952.1 MiB`**（`998,342,656 B`，较 W191 `54.03s / 997.5 MiB` **`-45.4 MiB`**，首次跌破十进制 `1.00 GB`）。
3. **端到端全冷用户程序 `zxc build calc.zx --mode app --no-cache --optimize small --out calc_bin`**（空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`，`calc_bin '{"a":19,"b":23}'` 输出 `42`）：
    - 2 轮实测：**`4.72s / 314.0 MiB`**（第 1 轮）、**`4.21s / 314.2 MiB`**（第 2 轮，`zxc` footprint `78.4 MB`）；分段实测 `Full cold 4.22s` / `Cold ZXC_CACHE + warm ZIG_GLOBAL 3.56s` / `Warm both 0.78s`。诊断确认 Zig `0.17.1` 标准库在 Apple Silicon 下已自带 ARM64 `sha256h`，故冷态 `zxc build` 的 `+1.34s` 余量源自 `packages/cli/src/cli/toolchain/workflow/` 解包工作流本身（`3.56 - 0.78 = 2.78s` vs 纯 `tar --zstd` `1.44s`），列为下波靶标。
4. **全量目标回归与门禁（全部以 `w192-stage2` 为 `-Dstage0`）**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — **PASS**；
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=8` — **PASS**；
    - `packages/compiler` `zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=0` — **PASS**；
    - `packages/cli` `zig build` + `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — **PASS**；
    - `packages/test` `zig build -j2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4 test-standard-json test-slice-views test-tagged-union test-contracts test-types-sharding` — **PASS**；
    - `packages/test/tests/standard/resources/crypto_test.zig` (`-OReleaseSmall` 直跑 5/5) — **PASS**；
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve` — **`AUDIT=PASS`**（`PROD_ZIG NET=-12`、`ptrCast=-1`）；
    - `check_repo_rules.py --files --base HEAD --check-serve` — **`REPO_RULES=PASS`**。
