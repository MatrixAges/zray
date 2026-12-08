# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **端到端 `zray -> bin` 全冷 `100x Phase B2`**（耗时 + 峰值 RSS），余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **核心 KPI 红线（已持久化写入 `AGENTS.md` / `todos_diagnosis.md` / `perf_rss_100x_diagnosis.md` / `user_request.log`）**：
    - **100 倍优化目标**在**耗时**与**峰值内存（RSS）**两个维度上都必须以**端到端 `zray -> bin` 全冷总构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig`。
- **刷新后固定 `stage0` 引导器**：`.zig-cache/verification-tmp/w188-stage2/bin/zxc-bootstrap`（`11.88 MB`，SHA-256 `b32a1eaf4f74cf09e7b1f970fc5381aa927dfbc1485ed6b7c1719ba0a03e0ae4`；同时保留 `.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`）。
- **最新实测（`Phase B2` Part 15 · Tier 2 3 阶段全验 · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - **端到端全冷 `bin/zxc-bootstrap`**（空 `--cache-dir`）：`w188-stage2` **`71.23s real`** / **`1.20 GB` (`1,200,472,064 B`, `1.12 GiB`) max RSS**；`w188-stage3` **`71.61s real`** / **`1.20 GB` (`1,199,931,392 B`, `1.12 GiB`) max RSS**（较 Wave 186 `102.73–105.93s / 3.58–3.64 GB` **`-31.1s to -34.7s` 墙钟 / `-3.0x` RSS**）。
    - **端到端全冷 10 行用户程序 `zxc build calc.zx --no-cache --optimize small --out app_bin`**：**`5.63s real` / `314.7 MiB` (`330.0 MB`) max RSS**（`zxc` footprint `58.3 MiB`，较 Wave 186 `7.71–7.75s / 1,132 MB` **`-3.4x` RSS / `-2.08s+` 墙钟**；`./app_bin '{"a":2,"b":3}'` -> `{"sum":5}`）。
    - **`w188-stage2` `smoke_stage1.py`**：**`5.87s wall / 233 MB max_rss / 11.88 MB bin`** — **`STAGE1_SMOKE=PASS`**。
    - **3 阶段 Fixpoint 与 6/6 清单 Parity**：`sha256(w188-stage2) == sha256(w188-stage3)`（`b32a1eaf...`）；6/6 清单（`collections`、`execution`、`growth`、`host`、`io`、`main`）全部 `PARITY_OK`。
    - **回归测试与门禁**：`compiler` `test`（`p4`）、`compiler` `test-rx`（`p0`）、`cli` build+`test`（`p4`）、`packages/test` Batch A+B（`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts`、`test-types-sharding`，`-j2`）、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 2. 本波已完结项（`Phase B2` Part 15 · Tier 2）

1. **`cli/toolchain.zig` 流式 `tar -xJf` 解包（`zxc build` 冷 RSS `-3.4x`）**：[toolchain.zig](../../packages/cli/src/cli/toolchain.zig) 为非 Windows `>= 1 MiB` `.xz` 嵌入式工具链新增流式 `tar -xJf - -C <dir>` 并保留 Zig 内置 `xz` 解压回退，消除 ~550 MB 固实解压缓冲区滞留峰值。
2. **DFS 字节均衡 `N=4` 分区**：[owners.zx](../../packages/compiler/src/backends/zig/partition/layout/owners.zx)、[model.zx](../../packages/compiler/src/backends/zig/partition/layout/model.zx)、[roots.zx](../../packages/compiler/src/backends/zig/partition/layout/roots.zx)、[root.zx](../../packages/compiler/src/backends/zig/partition/layout/root.zx)、[plan.rx](../../packages/compiler/src/backends/zig/partition/layout/plan.rx) 替换原 200 倍倾斜两段前缀切分并移除 `genz/partition_groups` 调用；实测 `main` `9.53 / 9.98 / 9.67 / 9.85 MB`、`execution` `10.01 / 10.14 / 10.34 / 10.58 MB`。
3. **根 `signatures.zig` 瘦身**：[library.zig](../../packages/compiler/src/backends/zig/library.zig) 沿内联与单变体拷贝链裁剪 `root_decl_names`，将根 `signatures.zig` 压至 `21 KB`（`main`）/ `2.1 KB`（`execution`）。
4. **冷构建 `pack_sources` UAF 修复**：[modules.zig](../../packages/compiler/src/backends/zig/modules.zig) `Sources.Frame.commit` 修复 `cache.pack_sources == true` 时 `step.reuse` 引用临时 worker arena 导致的 `packages/cli` SIGSEGV，改为读取 `cache.entries.getPtr(found.name).?.source`。

## 3. 下一波主攻方向（Wave 189：`N=8` 均衡分区、共享去重与用户冷构建）

1. **解锁 `-Dgenerated-partitions=8` 均衡分区（探测已达 `631.7 MiB` 冷 RSS）**：在 [library.zig](../../packages/compiler/src/backends/zig/library.zig) / `genz` `functionSignatureDeclarations` 与 `file.variants` 补齐跨分区 `callThread` 函数签名导出，消除 `N=8` 试测时暴露的既有 `has no member named 'callThread'` 缺口，将冷自举 RSS 再砍半（`1.20 GB -> ~632 MiB`）。
2. **消除 `main` 与 `execution` `1,075` 共享模块（`11.43 MB`）重复编译并继续削减 `compile exe zxc-bootstrap`（`~17s / ~1 GB`）与 `types.zig`/`types/`（`9.06 MB` + `11.52 MB`）**。
3. **继续优化冷 `zxc build calc.zx`（当前 `5.63s / 314.7 MiB`）**：聚焦下游 `zig build-exe`（`compiler_rt` 等）冷耗时与峰值内存。
4. 随后推进 `Phase C1+C2` 缓存及 `Stage 4` 余项（`S4-A2b` / `S4-B1` / `S4-D4`）。当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`（`packages/test` Batch A/B 使用 `-j2`）。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig`、`tests/collections/predicate_order`，以及 `test-toolchain`（`standalone_test.ts:58` 查找 `toolchains/<digest>` 与 Wave 111 `locations.zx` `toolchains/zig/<digest>` 既有路径错位；其内嵌解包构建子测已通过）。
