# Wave 479: 迁出 `unreferenced.zig` 五组核心算法与删除 `local_ref_sites.zig`/`resolve_refs.zig`（`-414L` Zig）

**结论**：3 路并行完成 `zx/modules/unreferenced.zig` 五组核心纯算法迁入 [unreferenced/](../../../packages/compiler/src/zx/modules/unreferenced/entry.rx)（`-319L` Zig）、[local_ref_sites.zig](../../../packages/compiler/src/rx/analysis/project/mixed/local_ref_sites/plan.zx)（`-95L`）与 [resolve_refs.zig](../../../packages/compiler/src/rx/analysis/store/resolve_refs/run.rx)（`-70L`）迁入纯 RX/ZX 并物理删除后两份 `.zig`；`PROD_ZIG_NET=-414`（`DEL_FILES=2`）、`smoke_stage1`、`compiler test`、`cli` 与 `test-semantic-lint`/`test-state`/`test-state-runtime`（33/33 E2E）及 `--wave-gate` 全绿。

- **Self-Hosting / Perf**: `PROD_ZIG +216/-630`（`NET=-414`, `DEL_FILES=2`, `MAX_SINGLE=+35` `zx.zig`, `SEED_NET=0`, `entries.zig=+0`, `mutable_opaque=+0`, `zig:*=+0`）；`STAGE1_SMOKE=PASS`（`wall=9.83s`、`max_rss=335MB`、`bin=12.86MB`，CLI `19,059,536 B`；首次热身运行 `12.57s` 后复测 `9.83s`）
- **Verify**（按 `2026-12-16` 变更规模分级规则执行增量 `stage1` + 受影响全套单测/E2E）：新改 `.zx`/`.rx` 全量 `zxc lint` 零报错；`compiler test` 全过；`test-semantic-lint`（含 `unreferenced` 6/6 / `workspace` 15/15 / `lint comments` 16/16）、`test-state`（3/3 基准）与 `test-state-runtime`（33/33 E2E）全过；`npm run test:rules` **49/49**；`REPO_RULES=PASS`（`unref=0`）；`AUDIT=PASS POW=PASS`

## 核心改动

- **未引用分析核心算法自举（`packages/compiler/src/zx/modules/unreferenced/`）**：在现有 [modules/facade](../../../packages/compiler/src/zx/modules/facade/facade.rx) 接入统一 `Unreferenced` 入口，将 `tokenizeZx`/`scanZxExports`、`scanRxExpressionAliases`、`buildReport` 筛选排序、`remapPackagePath`/`normalizeWorkspacePath` 与 `formatMergedJson`/`formatFinding`/`writeSummary` 迁入纯 RX/ZX，保持 `unreferenced.zig` 公开 API 与 JSON 输出完全兼容并净删 `319L` Zig。
- **局部引用点克隆自举（`local_ref_sites/plan.zx`）**：将 `local_ref_sites.zig` 的 `$lref.`/`$store.$hooks/` 调用链后缀克隆与编号逻辑迁入 [plan.zx](../../../packages/compiler/src/rx/analysis/project/mixed/local_ref_sites/plan.zx) 经 `execution_facade` `RxPlanLocalRefSites` 接入 [zx.zig](../../../packages/compiler/src/rx/analysis/project/mixed/zx.zig)（`+35L`）并物理 `git rm` 原 `.zig`。
- **原生引用解析与同步检查统一自举（`resolve_refs/`）**：在 [resolve_refs/](../../../packages/compiler/src/rx/analysis/store/resolve_refs/run.rx) 经 `rx_analysis_facade` 用 `RxResolveRefs` 替代原单一 `RxCheckNativeRefSync`，复用既有 `app_state/ref_sync.rx` 循环检查、`registry.zig`（`+35L`）并物理 `git rm` `resolve_refs.zig`。
- **Diff**: `总 Zig 净删行 -414`（`+216/-630`，删 `local_ref_sites.zig`/`resolve_refs.zig`、`unreferenced.zig -319L`），`单文件最大 Zig 净增 +35`（`zx.zig`/`registry.zig`），`seed Zig 净变 +0`；零 `--serve` 或 worktree 残留。
