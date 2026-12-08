# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **端到端 `zray -> bin` 全冷 `100x Phase B2`**（耗时 + 峰值 RSS），余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **核心 KPI 红线（已持久化写入 `AGENTS.md` / `todos_diagnosis.md` / `perf_rss_100x_diagnosis.md` / `user_request.log`）**：
    - **100 倍优化目标**在**耗时**与**峰值内存（RSS）**两个维度上都必须以**端到端 `zray -> bin` 全冷总构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig`。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/w188-stage2/bin/zxc-bootstrap`（`11.88 MB`，SHA-256 `b32a1eaf4f74cf09e7b1f970fc5381aa927dfbc1485ed6b7c1719ba0a03e0ae4`；保留 `.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`）。
- **最新实测（`Phase B2` Part 17 · Tier 1 · 根类型自封闭分片 `abi_00`）**：
    - **端到端全冷 `bin/zxc-bootstrap`**（空 `--cache-dir`，`-Doptimize=ReleaseSmall`）：
        - `N=4`：**`71.47s real`** / **`1,003.4 MiB`**（`1,052,131,328 B`，较 W189 `-148.3 MB`）
        - `N=8`：**`59.39s real`** / **`993.6 MiB`**（`1,041,891,328 B`，较 W189 `-171.9 MB`）
        - `N=12`：**`53.53s real`** / **`997.0 MiB`**（`1,045,446,656 B`，较 W189 `-163.9 MB`；全链路 `max_rss` 首破 **`1 GiB`**，较 W186 `-3.6x` RSS / `-1.95x` 墙钟）
    - **根 `types.zig` 瘦身实测**：`main/types.zig` **`2.9 MB -> 170 KB`（-94.2%）**、`execution/types.zig` **`3.6 MB -> 155 KB`（-95.8%）**；`abi_00_*.zig` 对 `types_all.zig` 零引用。
    - **端到端全冷 10 行用户程序 `zxc build calc.zx --no-cache --optimize small --out app_bin`**：**`5.63s–6.23s real` / `313–315 MiB` max RSS**（分段拆解：`cold unpack only = 4.92s` vs `cold zig_global only = 1.43s` vs `warm --no-cache = 0.75s` — **78% 冷耗时为 `.tar.xz` 首解**）。
    - **`smoke_stage1.py`**：`w190-stage1` `6.71s / 238 MB / 11.88 MB`、`w190-stage2-p4` **`6.56s / 228 MB / 11.88 MB`** — **`STAGE1_SMOKE=PASS`**。
    - **回归测试与门禁**：`compiler` `test`（`p4` & `p8`）、`compiler` `test-rx`（`p0`）、`cli` build+`test`（`p4`）、`packages/test` `test-types-sharding`、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 2. 本波已完结项（`Phase B2` Part 17 · Tier 1）

1. **根类型 `abi_00` 自封闭隔离与根 `types.zig` 裁剪**：[root_files.zx](../../packages/compiler/src/backends/zig/output/type_shards/root_files.zx)、[root_scope.zx](../../packages/compiler/src/backends/zig/output/type_shards/root_scope.zx)、[buckets.zx](../../packages/compiler/src/backends/zig/output/type_shards/buckets.zx)、[render/root_facade.rx](../../packages/compiler/src/backends/zig/output/type_shards/render/root_facade.rx)、[replace_types.zx](../../packages/compiler/src/backends/zig/output/type_shards/replace_types.zx)、[finish.rx](../../packages/compiler/src/backends/zig/output/type_shards/finish.rx)、[run.rx](../../packages/compiler/src/backends/zig/output/type_shards/run.rx) 等将根入口闭包隔离入 `types/abi_00_*.zig`，精简 `types.zig`（`-94–96%`），完整门面移入 `types_all.zig` 专供分片互引，并保持 `partitions == 0` 及 `test-types-sharding` 完全兼容。

## 3. 下一波主攻方向（Wave 191：直击 `zxc build` 首解 `+4.17s` 与 `compile exe` `17s` / `1,075` 共享模块）

1. **用户冷构建 `zxc build calc.zx` 首解提速（消除 `+4.17s / 78%` `.tar.xz` 解包耗时）**：实测 `zstd` 与支持 `zstd` 的 `bsdtar 3.5.3` 已就绪（`packages/std/src/zlib/zstd/` 亦有解码实现）；改用极速压缩或流式并发冷解包（如 `tar.zst`、`zstd` 直解并保留 `.xz` 回退），目标直接把冷 `zxc build calc.zx` 从 `5.6–6.2s` 压至 **`~1.5–2.2s`**。
2. **削减 `compile exe zxc-bootstrap`（当前唯一剩余 `17s / ~993 MiB` 大头）与 `main`/`execution` `1,075` 共享模块（`11.43 MB`）重复编译**：定位 `compile exe zxc-bootstrap` 耗时/峰值组成，去重或分区/归档共用对象，向 `< 40s / <= 600–700 MiB` 推进。
3. 随后推进 `Phase C1+C2` 缓存及 `Stage 4` 余项（`S4-A2b` / `S4-B1` / `S4-D4`）。当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig`、`tests/collections/predicate_order`，以及 `test-toolchain`（`standalone_test.ts:58` 查找 `toolchains/<digest>` 与 Wave 111 `locations.zx` `toolchains/zig/<digest>` 既有路径错位）。
