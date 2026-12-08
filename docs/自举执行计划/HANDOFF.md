# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **端到端 `zray -> bin` 全冷 `100x Phase B2`**（耗时 + 峰值 RSS），余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **核心 KPI 红线（已持久化写入 `AGENTS.md` / `todos_diagnosis.md` / `perf_rss_100x_diagnosis.md` / `user_request.log`）**：
    - **100 倍优化目标**在**耗时**与**峰值内存（RSS）**两个维度上都必须以**端到端 `zray -> bin` 全冷总构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig`。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap`（`11.86 MB` / `12,438,544 B`，SHA-256 `5379a359b8b2822d7aa6ca07387c9684d5bbe4d5779138c8c8d85a06c2576a37`；保留 `.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`）。
- **最新实测（`Phase B2` Part 19 · Tier 2 里程碑：`collections`/`growth` 并入 `main` + ARM64 硬件 SHA-256 + 固定引导器刷新）**：
    - **Tier 2 不动点与 4/4 清单等价**：`w192-stage2 == w192-stage3` 逐比特一致（`5379a359...`），`main` / `execution` / `io` / `host` 合计 `9,679` 份生成文件 `diffs=0`。
    - **端到端全冷 `bin/zxc-bootstrap`**（空 `--cache-dir`，`-Doptimize=ReleaseSmall`）：
        - `N=4`：**`70.78s real`** / **`975.3 MiB`**（`1,022,689,280 B`）
        - `N=8`：**`58.96s real`** / **`958.2 MiB`**（`1,004,781,568 B`，较 W191 **再降 `-36.6 MiB`**）
        - `N=12`：**`54.65s real`** / **`952.1 MiB`**（`998,342,656 B`，较 W191 **再降 `-45.4 MiB`**，首次低于十进制 `1.00 GB`，较 W186 **-3.7x RSS / -1.94x 墙钟**）
    - **端到端全冷 10 行用户程序 `zxc build calc.zx --mode app --no-cache --optimize small --out calc_bin`**（空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`）：
        - **`4.21s–4.72s real` / `314 MiB`** max RSS（`Cold ZXC_CACHE` `3.56s` / `Warm both` `0.78s`，`zxc` footprint `78.4 MB`）。
    - **`smoke_stage1.py`**：3 轮 **`5.56s–5.60s / 236–237 MB / 11.86 MB`**（较 W191 `6.61s` **提速 `-1.05s`**）— **`STAGE1_SMOKE=PASS`**。
    - **回归测试与门禁**：`compiler` `test`（`p4` & `p8`）、`compiler` `test-rx`（`p0`）、`cli` build+`test`（`p4`）、`packages/test` 5 项定向套件 + `crypto_test.zig`（5/5）、`audit_wave.py`（`AUDIT=PASS`，`PROD_ZIG NET=-12`，`ptrCast=-1`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 2. 本波已完结项（`Phase B2` Part 19 · Tier 2 里程碑）

1. **吸收 `collections`/`growth` 入分区 `main` 清单与刷新固定 `stage0`**：[entries.zig](../../packages/compiler/build/entries.zig) 与 [parser.zig](../../packages/compiler/build/parser.zig) 将 `members_facade`、`auxiliary_facade`、`requests_facade` 并入分区 `main`（`6 -> 4` 清单），消除独立 `collections`/`growth` 元数据与未分区导出模块，并完成 `w192-stage2 == w192-stage3` Tier 2 刷新（`w192-stage2` 原生具备 W189 `callThread`、W190 `abi_00` 与 W191 `types_ref` 能力）。
2. **ARM64 硬件 SHA-256 与去 `@ptrCast`**：[sha256.zig](../../packages/std/src/crypto/sha256.zig) 补齐 `.aarch64` `.sha2` 向量块加载与汇编轮函数（`-OReleaseSmall` 对 `71 MB` 仅计算耗时 `45 ms`，`@ptrCast -1`），并在 [crypto_test.zig](../../packages/test/tests/standard/resources/crypto_test.zig) 补齐 `sha256`/`sha256Parts` 边界与流式校验。

## 3. 下一波主攻方向（Wave 193：深挖 `zxc` 冷解包 `+1.34s` 开销与 `compile exe zxc-bootstrap` `952 MiB / 16s` 单体）

1. **追查并消除 `zxc build` 冷态工具链解包的额外 `+1.34s`（`2.78s` vs 纯 `tar --zstd` `1.44s`）**：排查 [packages/cli/src/cli/toolchain/workflow/](../../packages/cli/src/cli/toolchain/workflow/) 中的 `hash.zx`（`in.archive` 全量字节数组值拷贝/分配）、`begin_probe`/`probe` 与 `resources.tar.gz` 解包，将 `zxc build calc.zx` 全冷压向 `~2.6–2.9s`；同时探索免解包/按需按文件或增量只解关键目录以真正冲击 10x–100x。
2. **打破 `compile exe zxc-bootstrap` 的 `~952 MiB / 16s` 唯一瓶颈与消除 `main` / `execution` `1,065` 共享模块（`11.51 MB`）重复编译**（定位 `compile exe` `--time-report`/内存组成并拆解共享静态对象/分区）。
3. 随后推进 `Phase C1+C2` 缓存及 `Stage 4` 余项（`S4-A2b` / `S4-B1` / `S4-D4`）。当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig`、`tests/collections/predicate_order`，以及 `test-toolchain`（`standalone_test.ts:58` 查找 `toolchains/<digest>` 与 Wave 111 `locations.zx` `toolchains/zig/<digest>` 既有路径错位）。
