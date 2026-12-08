# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **端到端 `zray -> bin` 全冷 `100x Phase B2`**（耗时 + 峰值 RSS），余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **核心 KPI 红线（已持久化写入 `AGENTS.md` / `todos_diagnosis.md` / `perf_rss_100x_diagnosis.md` / `user_request.log`）**：
    - **100 倍优化目标**在**耗时**与**峰值内存（RSS）**两个维度上都必须以**端到端 `zray -> bin` 全冷总构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig`。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 14 · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - **端到端全冷 `bin/zxc-bootstrap`**（空 `--cache-dir` + `--summary all`）：**`87.58s real`**（较 `102.73–105.93s` **`-15.15s to -18.35s`**）/ **`1.49 GB` max RSS**（`1,602,437,120 B`，较 `3.58–3.64 GB` **`-2.15 GB / -2.4x`**）；其中 `compile exe zxc-bootstrap` **`~1m / 3G -> 17s / 1G`**。
    - **端到端全冷 10 行用户程序 `zxc build calc.zx --no-cache --optimize small`**：**`7.60s real` / `669 MB (638 MiB)` max RSS**（footprint `662 MB`，较 `1,132 MB / 1.05 GB` **`-441 MiB / -40.9%`**）。
    - **增量 `w187-verify-stage1` `smoke_stage1.py`**：**`6.57s wall / 357 MB max_rss / 11.44 MB bin`** — **`STAGE1_SMOKE=PASS`**。
    - **回归测试与门禁**：`compiler` `test`、`compiler` `test-rx -Dgenerated-partitions=0`、`cli` build+`test`、`packages/test` Batch A+B（`-j2`）、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 2. 本波已完结项（`Phase B2` Part 14）

1. **`cli/toolchain.zig` 冷解包止漏（`-40.9%` RSS）**：[toolchain.zig](../../packages/cli/src/cli/toolchain.zig) `extractArchive` 为 `xz()`/`gzip()` 切换 `std.heap.smp_allocator`，移除不释放 `scratch` Arena 引起的 `441 MiB` 滞留峰值。
2. **`execution` 分区拆出与 `.io` 隔离（自举冷 RSS `-2.4x`、墙钟 `-18s`）**：[entries.zig](../../packages/compiler/build/entries.zig) + [parser.zig](../../packages/compiler/build/parser.zig) 将仅有的 2 个 `requires_io = true` 入口留在未分区 `.io`，将其余 5 个纯 `execution` 入口（`3,828` 文件 / `40.46 MB`）分区缓存为 `execution_objects/zxc_partition_0..3.o`，通过 [execution_host.zig](../../packages/compiler/build/partition/execution_host.zig)（零 `@ptrCast` / 零 `anyopaque`）与 [execution_hooks.zig](../../packages/genz/src/zx/execution_hooks.zig) 对接 `genz`。
3. **`partitions=0` 兼容性修复**：[checksum.zx](../../packages/compiler/src/inputs/snapshot/envelope/checksum.zx) 改用无 `Blake3State` 的 `bytes.fromText(encoding.encodeHex(crypto.blake3(in)))`，[standard_types.zig](../../packages/compiler/build/standard_types.zig) 将 `@"std:crypto/blake3"` 回切至 `execution.native`。

## 3. 下一波主攻方向（`.zig -> bin` 均衡分区、共享去重与用户冷构建）

1. **修复 [owners.zx](../../packages/compiler/src/backends/zig/partition/layout/owners.zx) 分区严重倾斜并测试 8/12 分区**：当前 `main`（`20.68 / 16.79 / 2.06 / 0.11 MB`）与 `execution`（`13.64 / 18.11 / 8.58 / 0.00 MB`）两段前缀哈希严重失衡；均衡切分可同步压低 `partition-objects`（`24s`）/`execution-partition-objects`（`28s`）墙钟与 `1.49 GB` 峰值 RSS。
2. **消除 `main` 与 `execution` `1,075` 共享模块（`11.43 MB`）重复编译并压缩 `types.zig`/`types/`（`9.06 MB` + `11.52 MB`）**。
3. **根据空 `XDG_CACHE_HOME` vs 空 `ZIG_GLOBAL_CACHE_DIR` A/B 诊断削减 `zxc build` 剩余 `7.60s / 638 MiB`**（暖工具链 `--no-cache` 实测 `0.97s / 260 MB`）。
4. 随后推进 `Phase C1+C2` 缓存及 `Stage 4` 余项（`S4-A2b` / `S4-B1` / `S4-D4`）。当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`（`packages/test` Batch A/B 使用 `-j2`）。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
