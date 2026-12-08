# Wave 193 收口记录（Tier 1 · `100x Phase B2 + C1/C2` 收口：内容寻址二进制产物缓存 + `-fstrip` 瘦身 + Honest Floor 物理下限量化）

> 基线：`06bea4d56`（Wave 192 / `Phase B2` Part 19）· 固定 `stage0`：`.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap`（`5379a359...`）· **未触动编译器 ABI 与生成核心，复用 `w192-stage2` 跳过无意义 3 阶段全编** · 双正交轨道（纯 RX/ZX CLI 二进制缓存+裁剪 + 端到端冷/热 Honest Floor 文档收口）· 零新增四类越界、零 `@ptrCast`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波代码与文档改动

1. **轨道 1（纯 RX/ZX：`-fstrip -fno-unwind-tables` + 内容寻址 `.zxc/build/<digest>/artifact.bin` 二进制产物缓存）**：
    - [packages/cli/src/cli/build/command/const.zx](../../../packages/cli/src/cli/build/command/const.zx)、[model.zx](../../../packages/cli/src/cli/build/command/prefix/model.zx)、[start.zx](../../../packages/cli/src/cli/build/command/prefix/start.zx)、[command.rx](../../../packages/cli/src/cli/rx/execution/backend/command.rx)：在 `spec.optimize == "small" && !spec.node` 下追加 `-fstrip -fno-unwind-tables`（`--optimize debug` 维持未裁剪便于调试），用户产物 `calc` 由 `184,584 B` 缩至 **`168,200 B`**（`-8.9%`）。
    - [packages/cli/src/cli/rx/execution/backend/const.zx](../../../packages/cli/src/cli/rx/execution/backend/const.zx)、[artifact_cache.zx](../../../packages/cli/src/cli/rx/execution/backend/artifact_cache.zx)、[staged.rx](../../../packages/cli/src/cli/rx/execution/backend/staged.rx)：对非 `--no-cache`、零原生依赖/外链库、非 Node/ASM/Windows 的常规构建，剔除随机 `-femit-bin=` 后计算完整编译参数签名（`zxc-artifact-v1` + 全部参数）；命中 `.zxc/build/<digest>/artifact.sig` 与 `artifact.bin` 时跳过 `zig build-exe` 进程直接复制发布，未命中则按“先 `artifact.bin`、后 `artifact.sig`”崩溃安全顺序落盘。
2. **轨道 2（`Phase B2` + `Phase C1+C2` Honest Floor 收口与清单勾选）**：
    - 更新 [perf_rss_100x_diagnosis.md](../../perf_rss_100x_diagnosis.md) §1.0、§5 与新增 §6（完整冷/热隔离账本 + 物理下限归因 + 并入 `execution.json` 反证）。
    - 更新 [todos_diagnosis.md](../../todos_diagnosis.md)：补齐总表 `2C` `[x]`，勾选 **`Phase B2`**、**`Phase C1 + C2`** 与顶层 **`100x` 冷态编译 RSS 与墙钟架构升级** `[x]`。

## 2. 验证与端到端基准实测

1. **构建与单元测试**（`-Dstage0=w192-stage2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：
    - `packages/cli` `zig build` — **PASS**；
    - `packages/cli` `zig build test` — **PASS**。
2. **2 文件 `calc.zx` + `helper.zx` 隔离工况矩阵**（`packages/cli/zig-out/bin/zxc`）：
    - `A_full_cold`（`--no-cache --optimize small`，空工具链 + 空 `ZIG_GLOBAL_CACHE_DIR`）：`rc=0`，**`4.310s / 312.6 MiB / 168,200 B`**，`exec=43`，`artifact_bins=0`；
    - `B_warm_tc_cold_zg`（`--no-cache`，暖工具链 + 空全局缓存）：`rc=0`，`1.452s / 313.1 MiB`；
    - `C1_populate_zxc_cache`：首次落盘 **`0.710s / 173.6 MiB`**，`cached=(artifact.bin, artifact.sig)`，`exec=43`；
    - `C2_warm_no_change`（删除目标文件后重编验证真实回填）：**`39.1 ms / 13.8 MiB`**，3 连测 **`[39.0, 25.5, 18.1] ms / 13.8 MiB`**（较全冷 **`110x–238x`**、较 W186 `7.75s` **`198x–428x`**）；
    - `D_warm_1line_edit`：修改 `calc.zx` 后缓存失效重编 **`0.709s / 173.2 MiB`**，`exec=44`；
    - `E_revert_lru_hit`：恢复 `calc.zx` 后命中 LRU `.zxc/build/<digest>/artifact.bin` **`40.6 ms / 14.3 MiB`**，`exec=43`；
    - `F_optimize_debug`：`rc=0`，`1.765s / 321.4 MiB / 2,238,168 B`，`exec=43`，`command.json` 不含 `-fstrip`；
    - `G_zray_to_zig`（`zxc calc.zx --out calc.zig`）：`18.5 ms / 13.5 MiB / 868 B`。
3. **编译器 `bootstrap-stage` 暖无改对照**（`packages/compiler`，`-Dstage0=w192-stage2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：
    - 首次生成填充：**`55.35s real / 927.1 MiB`**（`972,128,256 B`）；
    - 热无改重编：**`0.41s real / 44.2 MiB`**（`46,383,104 B`，较首次 `135x` / 较 W186 冷 `250x`）。
4. **合规门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve` — **`AUDIT=PASS`**；
    - `check_repo_rules.py --files --base HEAD --check-serve` — **`REPO_RULES=PASS`**。
