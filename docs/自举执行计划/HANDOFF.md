# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **端到端 `zray -> bin` 全冷 `100x Phase B2`**（耗时 + 峰值 RSS），余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **核心 KPI 红线（已持久化写入 `AGENTS.md` / `todos_diagnosis.md` / `perf_rss_100x_diagnosis.md` / `user_request.log`）**：
    - **100 倍优化目标**在**耗时**与**峰值内存（RSS）**两个维度上都必须以**端到端 `zray -> bin` 全冷总构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig`。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/w188-stage2/bin/zxc-bootstrap`（`11.88 MB`，SHA-256 `b32a1eaf4f74cf09e7b1f970fc5381aa927dfbc1485ed6b7c1719ba0a03e0ae4`；保留 `.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`）。
- **最新实测（`Phase B2` Part 16 · Tier 1 · `callThread` 跨分区解锁 `N=8 / N=12`）**：
    - **端到端全冷 `bin/zxc-bootstrap`**（空 `--cache-dir`，`-Doptimize=ReleaseSmall`）：
        - `N=4`：`71.23s` / `1.20 GB` (`w188-stage2`)
        - `N=8`：**`58.81s real`** / **`1.21 GB` (`1,213,743,104 B`)**（`main` `4.78–5.18 MB`/片，`execution` `5.06–5.55 MB`/片）
        - `N=12`：**`54.32s real`** / **`1.21 GB` (`1,209,352,192 B`)**（`partition-objects` **`9s`**、`execution-partition-objects` **`9s`**，末尾 `compile exe zxc-bootstrap` **`17s / MaxRSS: 1G`**；较 Wave 186 `102.73–105.93s` 提速近 **1.9–2.0x**）
    - **端到端全冷 10 行用户程序 `zxc build calc.zx --no-cache --optimize small --out app_bin`**：**`5.63s–6.23s real` / `313–315 MiB` max RSS**（分段拆解：`cold unpack only = 4.92s / 247 MiB` vs `cold zig_global only = 1.43s / 314 MiB` vs `warm --no-cache = 0.75s / 248 MiB` — **78% 冷耗时为 `.tar.xz` 首解**）。
    - **`smoke_stage1.py`**：`w189-stage1` **`6.53s / 236 MB / 11.88 MB`**、`w189-stage2-p8` **`5.93s / 235 MB / 12.30 MB`** — **`STAGE1_SMOKE=PASS`**。
    - **回归测试与门禁**：`compiler` `test`（`p8` & `p4`）、`compiler` `test-rx`（`p0`）、`cli` build+`test`（`p4`）、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 2. 本波已完结项（`Phase B2` Part 16 · Tier 1）

1. **跨分区 `callThread` 变体与 `StateLayout` 签名补齐**：
    - [unit_meta/model.zx](../../packages/compiler/src/backends/facade/unit_meta/model.zx)、[prepare.zx](../../packages/compiler/src/backends/facade/unit_meta/prepare.zx)、[attach_meta.zx](../../packages/compiler/src/backends/zig/function_files/attach_meta.zx)、[modules.zig](../../packages/compiler/src/backends/zig/modules.zig) 将 `batch.thread_needed` 纳入函数文件 `variants`/`inline_names`；
    - [prototype_thread.rx](../../packages/genz/src/analysis/module/workflow/execute/signature/prototype_thread.rx)、[prototype.rx](../../packages/genz/src/analysis/module/workflow/execute/signature/prototype.rx)、[resolve_types.zx](../../packages/genz/src/analysis/functions/body/execute/resolve_types.zx)、[library.zig](../../packages/compiler/src/backends/zig/library.zig) 与 [genz/src/zx/modules.zig](../../packages/genz/src/zx/modules.zig) 等接入 `LowerModuleSignatures` `thread_needed` 并修复 `in.thread` 在全局 `state_active == false` 下的 `StoredType.StateLayout` 解析。
2. **验证 `N=8` 与 `N=12` 均衡扩展**：`N=8` 与 `N=12` 全冷自举一次性通过，明确分片 `.o` 已降至 `9s`，剩余唯一 `>1 GB / 17s` 单步瓶颈为 `compile exe zxc-bootstrap`。

## 3. 下一波主攻方向（Wave 190：直击 `compile exe zxc-bootstrap` `1.21 GB / 17s` 与冷 `zxc build` 首解 `+4.17s`）

1. **拆分/瘦身 `compile exe zxc-bootstrap`（`17s / 1.21 GB` 唯一瓶颈）并去重 `1,075` 共享模块（`11.43 MB`）与 `types.zig`/`types/`（`9.06 MB` + `11.52 MB`）**：排查为何 `compile exe zxc-bootstrap` 仍吃 `1.21 GB / 17s`（如 `compiler`/`rx`/`rx_analysis`/`frontend` `.a` 预编缓存或按分区拆出 `zxc-bootstrap` 非分区大模块、以及共享 `main`/`execution` 公共对象与精简 `types` 导入），目标将全冷自举压破 `1.0 GB -> <= 600–700 MB`、墙钟压破 `40s`。
2. **用户冷构建 `zxc build calc.zx` 首解提速（消除 `+4.17s` `.tar.xz` 解包延迟）**：A/B 实测已确认冷启动 `6.23s` 中 `4.17s`（`78%`）消耗于首次 `tar.xz` 解压；评估将嵌入 Zig 工具链打包/冷解包改为极速压缩格式（如 `tar.zst` / `zstd` 流式解包，比 `xz` 快 5–15x），直接冲击 `zxc build` 冷耗时 **`6.23s -> ~1.5–2.2s`**。
3. 随后推进 `Phase C1+C2` 缓存及 `Stage 4` 余项（`S4-A2b` / `S4-B1` / `S4-D4`）。当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig`、`tests/collections/predicate_order`，以及 `test-toolchain`（`standalone_test.ts:58` 查找 `toolchains/<digest>` 与 Wave 111 `locations.zx` `toolchains/zig/<digest>` 既有路径错位）。
