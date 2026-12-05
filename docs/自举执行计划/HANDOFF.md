# 自举执行交接单（HANDOFF）

> 单文件覆写，不追加流水账。历史波次详情见 [waves/wave-160.md](waves/wave-160.md) 与 [README.md](README.md)。

## 1. 当前最新基线（Wave 160 已验收 · Stage 0 / 1 / 2A / 3 全部 100% `[x]`）

- **阶段铁律（已写入 `AGENTS.md` 与 `docs/user_request.log`）**：
    - **必须先 100% 完成 [todos_diagnosis.md](../todos_diagnosis.md)，全部 `[x]` 前严禁提前启动或夹带 [todos_self_hosted.md](../todos_self_hosted.md) 中的自举删 Zig 任务**。
    - Carbon 诊断整改期门禁使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`（返回 `AUDIT=PASS`）；待 `todos_diagnosis.md` 全部 `[x]` 后再切换 `--wave-gate`。
    - 所有 Swarm worker 必须使用 `workspace="inherit"`（严禁 worktree）且严禁在 worker 内运行 `zig build`；全部构建与测试由主控经 `scripts/run_bounded.py` 串行执行。
- **已验收波次**：Wave 160（纯 Carbon 诊断波，完成 `S1-A3` 第 2 项共享 `core/src/external_table/` 与 `FunctionTable`/`SignatureTable` 11 个冷原生列侧表拆分及全仓 `core`/`compiler`/`genz`/`cli`/`test` 迁移，修复自递归 `self_call` 守卫与 `Initializers.publish` `ir.FunctionTable.bind`，并完成 `S1-B1` 第 1 项 `StringInterner` 零拷贝评估定案与 `external_table_test.zig`/`string_interner_test.zig` 接入 `compiler-core-tests`；**Stage 1 全量 `[x]` 完结**）。
- **固定 `stage0` 引导器**（登记于 `.zig-cache/.cleanup-keep`）：
    - `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）
    - 注意：下游 `pkgs`/`cli`/`test` 目标因 `--standard-abi` 与 `ExternalTable` 变更，验证须以新编 `packages/compiler/zig-out/bin/zxc-bootstrap`（`stage1`）为 `-Dstage0`；下个 **Tier 2** 里程碑波完成三阶段自编译不动点后刷新固定 `stage2` 引导器并统一指针。
- **Wave 160 门禁与回归**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS`（`PROD_ZIG NET=+215`, `MAX_SINGLE=+42`, `SEED_NET=+0`, `EFF_RX_ZX=+100`, `unref=0`, `ptrCast=+0`, `bad_mem=0`）
    - `check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`；158 `.zx`/`.rx` `fmt --check` + `lint` & 53 `.zig` `ast-check`：`FMT_LINT_AST=PASS`
    - `smoke_stage1.py --timeout 30`（`STAGE1_SMOKE=PASS`, `9.7s`, `5014 modules analyzed, 3738 generated`）、`compiler` `zig build test`、`pkgs` `zig build`、`cli` `zig build` & `zig build test test-native-runtime`、`test-arena`（`ReleaseSafe` 含 `core-external-table` / `core-string-interner`）、`test-{type-merge,library-link,native-link,module-artifacts,link-boundaries,cache-codec,semantic-cache,persistent-cache,verification(74/74)}`、`test-{tagged-union,rx-runtime,rx-task-output(32/32),reduce-floating,filter-traces,map-traces,rx-store-runtime,rx-store-io}` 以及 CLI Node 测试 `store_paths_test.ts`（16/16）与 `watch_test.ts`（1/1）全部通过。

## 2. [todos_diagnosis.md](../todos_diagnosis.md) 剩余未勾选项与下一波优先计划（Wave 161）

当前剩余未完项目仅剩 6 组：`Stage 2B`（仅余 `Phase 2B-2b + 2B-3` `CanonicalStruct` 原子切换，解锁 `2C` 与 `4A`）、`Stage 2C`、`Stage 4A`、`Stage 4B`（余 `S4-B1` 内建 `Map<K,V>`/`Set<K>`）、`Stage 4C`（余 `S4-C3` `std:json`，前置 `S4-A1`）、`Stage 4D`（仅余终局 `S4-D4`）。

### 推荐方案 A（集中攻坚 `Stage 2B / Phase 2B-2b + 2B-3` 原子 `CanonicalStruct` 切换 — Tier 2 里程碑波）

1. `Stage 0` / `Stage 1` / `Stage 2A` / `Stage 3` 均已 100% `[x]`，现在是零干扰集中打通 **`Stage 2B` 唯一剩余项（`Phase 2B-2b + 2B-3` 原子 `CanonicalStruct` 切换）** 并执行 **Tier 2 里程碑验收** 的最佳窗口，直接解锁 `Stage 2C` 与 `Stage 4A`（及后续 `std:json`）：
    - 按包严格互斥 `--owns` 切分 3 名 Swarm worker（`workspace="inherit"`，worker 内禁止 `zig build`）：
        - Worker 1：`packages/genz`（解除 `element_storage.zx` `!visible_row` 与 `frozen.zx` `!built`，统一 `abi.native.<mod>.T == abi.layouts.<mod>.T` 与 `entry/public` 值优先 `CanonicalStruct`，退役双层 `view_value_*`）
        - Worker 2：`packages/std` & `packages/cli`（适配统一 `CanonicalStruct` 布局的原生标准库与 CLI 门面调用方）
        - Worker 3：`packages/compiler` & `packages/test`（`backends/hardware/root.zig`、全仓内部门面调用方与测试适配）
    - 完成后执行 **Tier 2** 验收：清缓存三阶段自编译（`stage1 == stage2 == stage3`）、8 清单 + `standard_abi` 逐字节对照、3 轮冷 `main` 基准及核心回归，并刷新 `.zig-cache/verification-tmp/` 固定 `stage2` 引导器。

### 备选路线 B（Tier 1 独立轨道：`Stage 4B / S4-B1` 内建不可变 `Map<K,V>` / `Set<K>`）

- 若本波优先保持轻量 Tier 1 节奏，可单开 `S4-B1`（内建不可变 `Map<K, V>` / `Set<K>` 前端类型 + `ZxMap` 唯一性分析与 COW），与 `Stage 2B` 完全独立，完成后即可将 `Stage 4B` 全量 `[x]`。

## 3. 测试与执行避坑清单（下波直接沿用）

- 运行 `packages/test` 时**始终显式传 `-Dstage0=../compiler/zig-out/bin/zxc-bootstrap` 与 `-Dgenerated-partitions=4`**（漏传 `-Dstage0` 会误触发旧冷种子生成器；0 分区 `test-verification` 会超 180s）。
- `packages/test` 批量命令使用 **`-j6`**，重型 Store 套件（`test-rx-store-runtime` / `test-rx-store-io`）拆单步配 **`-j4`**，可稳定控制在 `run_bounded.py` 12 GB RSS 上限以内且避免 `-j2` 过慢超时。
- 勿调用历史失效目标 `test-native-module-checks`（其依赖的 `zx/ir/native_modules.zig` 自 `b29312c3` 已删除）；核心 IR 单元测试统一接入 `packages/test/build.zig` 的 `compiler-core-tests`（经 `test-arena -Doptimize=ReleaseSafe -Dstage0=...` 实跑）。
