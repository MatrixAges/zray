# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **端到端 `zray -> bin` 全冷 `100x Phase B2`**（耗时 + 峰值 RSS），余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **核心 KPI 红线（已持久化写入 `AGENTS.md` / `todos_diagnosis.md` / `perf_rss_100x_diagnosis.md` / `user_request.log`）**：
    - **100 倍优化目标**在**耗时**与**峰值内存（RSS）**两个维度上都必须以**端到端 `zray -> bin` 全冷总构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig`。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/w188-stage2/bin/zxc-bootstrap`（`11.88 MB`，SHA-256 `b32a1eaf4f74cf09e7b1f970fc5381aa927dfbc1485ed6b7c1719ba0a03e0ae4`；保留 `.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`）。
- **最新实测（`Phase B2` Part 18 · Tier 1 · `type_shards` `types_ref` 指针化 + `.tar.zst` 工具链极速冷构建）**：
    - **端到端全冷 10 行用户程序 `zxc build calc.zx --mode app --no-cache --optimize small --out calc_bin`**（空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`）：
        - 常规 `PATH`（`tar --zstd`）：**`4.15s real` / `312.9 MiB`**（`328,105,984 B`，`zxc` footprint `78.4 MB`；较 W188 `5.63s–6.23s` **再提速 `-1.48s to -2.08s`**，较 W186 `7.75s / 1,132 MB` **-1.87x 耗时 / -3.6x RSS**）；
        - `PATH=""` 隔离（纯 Zig `std.compress.zstd.Decompress` 16 MiB 缓冲）：**`34.85s real` / `313.8 MiB`**（自 `48.96s` 压降 `-14.1s`）。
    - **端到端全冷 `bin/zxc-bootstrap`**（空 `--cache-dir`，`-Doptimize=ReleaseSmall`）：
        - `N=4`：**`71.41s real`** / **`977.3 MiB`**（`1,024,802,816 B`，较 W190 `-26.1 MiB`）
        - `N=8`：**`59.64s real`** / **`994.8 MiB`**（`1,043,169,280 B`）
        - `N=12`：**`54.03s real`** / **`997.5 MiB`**（`1,045,987,328 B`，较 W186 **-3.6x RSS / -1.96x 墙钟**）
    - **`smoke_stage1.py`**：`w191-stage1` **`6.61s / 234 MB / 11.89 MB`** — **`STAGE1_SMOKE=PASS`**。
    - **回归测试与门禁**：`compiler` `test`（`p4`）与 `test-rx`（`p0`）、`packages/test` `test-types-sharding`（`p4`）、`cli` build+`test`（`p4`）、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 2. 本波已完结项（`Phase B2` Part 18 · Tier 1）

1. **淘汰 `types_all.zig`（`6.8 MB`）改用 1 行 `types_ref/b_<hex>.zig` 指针模块**：[const.zx](../../packages/compiler/src/backends/zig/output/type_shards/const.zx)、[render/aliases.zx](../../packages/compiler/src/backends/zig/output/type_shards/render/aliases.zx)、[render/shard_aliases.zx](../../packages/compiler/src/backends/zig/output/type_shards/render/shard_aliases.zx)、[render/ref_files.rx](../../packages/compiler/src/backends/zig/output/type_shards/render/ref_files.rx)、[replace_types.zx](../../packages/compiler/src/backends/zig/output/type_shards/replace_types.zx)、[finish.rx](../../packages/compiler/src/backends/zig/output/type_shards/finish.rx) 取消分区模式 `types_all.zig` 生成与写盘，改为 65 份 1 行 `types_ref/b_<hex>.zig` 间接指针，保住 `abi_00` 闭环零出边并令 `N=4` 冷 `max_rss` 再降 `-26.1 MiB` 至 `977.3 MiB`。
2. **`.tar.zst` 工具链打包与流式解包**：[pack.zig](../../packages/cli/build/toolchain/pack.zig) 于非 Windows 构建期将已校验上游 `.tar.xz` 重打包为 `.tar.zst`（`71.31 MB`，保留 `.tar.xz` 回退与 `resources.json` `.xz` 协议）；[toolchain.zig](../../packages/cli/src/cli/toolchain.zig) 检测 `\x28\xb5\x2f\xfd` 魔数优先走 `tar --zstd -xf -` 并配备 16 MiB 滑动窗 `std.compress.zstd.Decompress` 回退，将冷 `zxc build calc.zx` 压至 **`4.15s / 312.9 MiB`**。

## 3. 下一波主攻方向（Wave 192：直击 `compile exe zxc-bootstrap` `~994 MiB / 17s` 单体与 `1,065` 共享模块）

1. **打破 `compile exe zxc-bootstrap` 的 `~994 MiB / 17s` 唯一瓶颈与消除 `main` / `execution` `1,065` 共享模块（`11.51 MB`）重复编译**：
    - 诊断证实 `compile exe zxc-bootstrap` 仍同时把 `compiler` + `frontend` + `genz` + `rx` + `rx_analysis` + `io` + `growth` + `collections` + `main/root` + `execution/root`（含 157 个内嵌 `zxc_module_*`、`l_zx` 341 KB 等）塞进单次 `zig build-exe` ZCU 编译；且 `main` 与 `execution` 间 `1,065` 个同名模块（`11.51 MB`）分别编进两组分区 `.o`。
    - 先用 `--time-report` / 小型试点拆解 `compile exe` 峰值内存来源，推动将 `1,065` 共享模块与静态子库（如 `io`/`growth`/`collections`/`compiler`）分区或 `.a`/`.o` 独立缓存，向冷 `bin/zxc-bootstrap` `< 40s / <= 600–700 MiB` 推进。
2. **进一步削减 `zxc build calc.zx` 的 `4.15s`（其中 `tar --zstd` + APFS 落盘 20,792 个交叉工具链文件占 `1.44s`、冷 `zig build-exe` 编 `std` 占 `1.43s`、重复 `tar`+`zig` 启动开销可继续深挖）**。
3. 随后推进 `Phase C1+C2` 缓存及 `Stage 4` 余项（`S4-A2b` / `S4-B1` / `S4-D4`）。当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig`、`tests/collections/predicate_order`，以及 `test-toolchain`（`standalone_test.ts:58` 查找 `toolchains/<digest>` 与 Wave 111 `locations.zx` `toolchains/zig/<digest>` 既有路径错位）。
