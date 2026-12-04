# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 146 收口）

- **最新主干基线**：`master`（本波提交即推送，工作区干净；3-compaction 熔断上限已更新至 `AGENTS.md` / `relay_goal_session.py` / `ORCHESTRATOR.md` / `SKILL.md` 并记入 `docs/user_request.jsonl`）
- **固定引导器（`stage0`）**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（SHA-256: `7c2ef6b16bc1858bfe7320eb9e1eba162f6cbd688a98bbaa66c5a8851d65874b`，已登记于 `.zig-cache/.cleanup-keep`；`stage1 == stage2 == stage3` 精确逐字节不动点）
- **历史可比基准**：`wave144-stage2` 冷 `main` 中位 `wall=6.768s / cpu=21.076s` → `wave146-stage2` 冷 `main` 中位 `wall=7.706s / cpu=21.407s`（`Δ wall +0.938s / cpu +0.331s`，位于单阶段 `1.0s` 容差内）
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`；`Stage 1` 除延后的 `S1-A3` `ExternalFunctionTable` 跨包侧表与 `S1-B1` `StringInterner` 按需接入外已全部 `[x]`；已进入 `Stage 2`（`W2a` `ZxSlice(T)` 待启）。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：累计先行物理删除 31+ 个生产 `.zig`（本波净删 `-1,154L` / `DEL_FILES=21`）。

## 2. 本波（Wave 146）已完成交付

- **Track 1（基线回归修复 + `SH1-A/B` 轻包收口）**：
    - 修复 `packages/compiler/src/zx/analysis/expression.zig:135`、`zx/frontend/parse_expression.zig:129,131` 与 `zx/frontend/format_xml.zig:289` 三处 Zig RLS arena 拷贝先于分配泄漏（`test-expression-bindings` `ReleaseSafe` 40/40 零泄漏、`test-xml-expression` `ReleaseSmall` 15/15 零泄漏）。
    - 修复 `packages/test/tests/library/imports/native_conflicts_test.zig:63` `.seed` → `.borrow`（`native_conflicts_test` 4/4 通过）及 `packages/pkgs/src/root.zig` `Index.validate` 分配器（`test-package-index-resources` 6/6 零泄漏）。
    - 物理删除 `packages/pkgs/src/workspace.zig`（`-49L`），统一 `pkgs/src/lock/native.rx` 并裁剪 `pkgs/build/source.json`（8→3 入口）；删除 `packages/lint/src/root.zig` 147L `lint.rx` BFS 展平器并将 `format_xml.zig` 收口至 `formatText`；清理 `zx/analysis/binding_path.zig` 死函数（共 `-291L`）。
- **Track 2（`zx/modules/artifact/type_builder` 全量纯 ZX 自举）**：
    - 新增 24 个纯 ZX 模块于 `packages/compiler/src/zx/modules/artifact/type_builder/`，经既有 `generated_frontend_modules_facade`（`TypeBuilderInit` / `TypeBuilderIsolate`）暴露，物理删除全部 10 个 `type_builder/*.zig`（`-444L`，`type_builder.zig` 净增 `+44L`）。
- **Track 3（`rx/analysis/project/mixed/{cutoff,relocate}` 全量纯 ZX 自举）**：
    - 新增 29 个纯 ZX 模块于 `packages/compiler/src/rx/analysis/project/mixed/{cutoff,relocate}/`，经既有 `generated_execution_rx_facade`（`RxMixedCutoffAnalyze` / `RxMixedRelocatePlan`）暴露，物理删除全部 10 个 `cutoff_*.zig`/`relocate_*.zig`（`-419L`，`relocate.zig` 净增 `+35L`）。

## 3. 本波（Wave 146）验收实测

- **工作量与架构门禁（`audit_wave.py --base HEAD --wave-gate --check-serve`）**：**`AUDIT=PASS POW=PASS`**
    - `PROD_ZIG`: `+248 -1402 NET=-1154 DEL_FILES=21`
    - `MAX_SINGLE`: `+44`（`type_builder.zig`，`<= +50`）| `SEED_NET`: `+0`
    - `GOV`: `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `prot_empty=True`, `diff_check=ok`, `serve_procs=0`
- **静态检查**：11/11 修改 `.zig` 过 `zig ast-check`；65/65 新增/修改 `.zx`/`.rx` 过 `zxc fmt --check` 与 `zxc lint`。
- **Tier 2 三阶段自编译与逐字节对照**：
    - `STAGE1 == STAGE2 == STAGE3 == 7c2ef6b16bc1858bfe7320eb9e1eba162f6cbd688a98bbaa66c5a8851d65874b`（`FIXED_POINT=EXACT`）
    - 5 清单（`collections`、`execution`、`growth`、`host`、`main`）三阶段输出逐字节完全一致（`ALL_MANIFESTS_PARITY=EXACT`）
- **回归测试（基于 `wave146-stage2`，`-Dgenerated-partitions=4`，`ZXC_RESIDENT_GENERATOR=0`）**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSafe`：PASS（全 3 套件）
    - `packages/cli` `zig build test -Doptimize=ReleaseSmall`：PASS
    - `packages/pkgs` `zig build -Doptimize=ReleaseSmall`：PASS
    - `packages/test` `test-expression-bindings` (`ReleaseSafe`, 40/40 0 leaks)、`test-xml-expression` (`ReleaseSmall`, 15/15 0 leaks)、`test-semantic-cache`、`test-module-artifacts`、`test-type-validation`、`test-type-merge`、`test-package-lock-graphs`、`test-package-lock-parsing`、`test-package-index-resources`、`test-rx-inference`、`test-rx-text`、`test-gateway`（86/86）、`test-types-sharding`、`test-library-publish`（全 12 套件）：**全部 PASS**

## 4. 已知遗留基线债务（非本波引入，供后续定向清理）

1. **`store_paths_test.ts`（15/16 PASS，仅 1 项失败）**：`RX Store check: identical contents in separate files` 在特定路径长度下触发共享 `collection` / `source_graph` 中的 `@memcpy arguments alias`（`ReleaseSafe` len=80 panic，`ReleaseSmall` len=87 报缺失 store，`generate` len=79 字节损坏）；`watch_test.ts` 在 `ReleaseSmall` 下已 1/1 通过。
2. **`test-library-link`（`ReleaseSmall`）**：`native_conflicts_test.zig` 已 4/4 通过，余 2 项既有失败（`rejection_test` duplicate package specifiers、`identity_test` owns library data）。
3. **Zig `0.17.1` macOS aarch64 编译器限制**：`-Odebug` 下 `parser.zig:421` 对 `zxc_partition_*.o` 启用 `-fno-llvm` 导致 `scratch.allocator().ptr` 跨 `_public_* -> _zxc_module_*` 传为 `0x0`（`test-expression-bindings` 崩溃，`ReleaseSafe` `-fllvm` 下 40/40 绿）；`zig test -Osafe` 编译 `test-xml-expression`/`test-library-link` 触发编译器自身 SEGV（`ReleaseSmall` 正常）。

## 5. 下一波（Wave 147）建议执行计划

- **模式**：`CODEX_DELEGATION=off`，继续使用原生 Antigravity `swarm`（3 个 `Gemini 4 Neon (Medium)` worker，单波硬上限 **90 分钟或 3 次压缩**）。
- **推荐选轨（二选一，开工前先核 `todos_diagnosis.md` / `todos_self_hosted.md`）**：
    - **方案 A（推荐：继续 `todos_self_hosted.md` 纯算法大步自举 + 修复 `store_paths_test.ts` `@memcpy` 别名 bug）**：
        - Track 1：修复 `collection`/`source_graph` `@memcpy arguments alias`（收口 `store_paths_test.ts` 16/16）+ 清理 `test-library-link` 2 项既有失败 + 剩余 `SH1-A`/`SH1-B` 零星 Zig。
        - Track 2 & Track 3：从 `genz/src/zx/`（`SH2-B`/`SH2-C`：`state_value/`、`iteration_value/`、`value_call/`、`functions/`、`expressions/`）或 `compiler/src/rx/analysis/`（`call/target.zig`、`store/registry.zig`、`project/contracts.zig`）各挑 1 个正交纯逻辑目录端到端迁入纯 ZX 并整批物理删除原 `.zig`，确保 `PROD_ZIG_NET <= -1,000`、`DELETED_PROD_ZIG >= 2`、`AUDIT=PASS POW=PASS`（Tier 1 快验即可，距上次 Tier 2 为 1 波）。
    - **方案 B（启动 `todos_diagnosis.md` Stage 2 `W2a` `ZxSlice(T)`）**：
        - 注意 `W2a` 为强串行 ABI 破坏波（需 `stage2 == stage3`），且修改集中于 `.zx` 与 `arena.zig`——若单开 `W2a` 需同步规划满足 `--wave-gate` 的正交纯 `.zig` 删除轨，或先在 `docs/todos_diagnosis.md` 明确 `W2a` 门禁策略后再实施。
