# Wave 480: 迁出 `unreferenced.zig` JSON 读写并删除 `ref_init_imports.zig`/`local_ref_init.zig`（`-206L` Zig）

**结论**：3 路并行完成 `zx/modules/unreferenced.zig` Collector JSON 格式化与轻量解析合并迁入纯 ZX（`-135L` Zig、零 `std:json`）、`ref_init_imports.zig`（`-91L`）与 `local_ref_init.zig`（`-43L` + `local_states.zig` 纯度检查）迁入 RX/ZX 并物理删除后两份 `.zig`；同步保留并合并 2026-12-16 13:35 巡检更新的 `G2` 优先级文档；`PROD_ZIG_NET=-206`（`DEL_FILES=2`）、`bin=12.84MB`（降 `-0.02MB`）、`smoke_stage1`、`compiler test`、`cli`、`test-semantic-lint`/`test-state`/`test-state-runtime`（33/33 E2E）及 `--wave-gate` 全绿。

- **Self-Hosting / Perf**: `PROD_ZIG +162/-368`（`NET=-206`, `DEL_FILES=2`, `MAX_SINGLE=+40` `compile_ref_init.zig`, `SEED_NET=0`, `entries.zig=+0`, `mutable_opaque=+0`, `zig:*=+0`）；`STAGE1_SMOKE=PASS`（`wall=11.57s`、`max_rss=333MB`、`bin=12.84MB`，CLI `19,095,264 B`）
- **Verify**（按变更规模分级执行增量 `stage1` + 受影响单测/E2E）：新改 26 份 `.zx`/`.rx` `zxc lint` 零报错；`compiler test` 全过；`test-semantic-lint`（10 套件含 `report-unreferenced` 6/6 / `policy` 4/4 / `barrel` 7/7 / `cli help` 31/31）、`test-state`（3/3 基准）与 `test-state-runtime`（33/33 E2E）全过；`npm run test:rules` **49/49**；`REPO_RULES=PASS`（`unref=0`）；`AUDIT=PASS POW=PASS`

## 核心改动

- **未引用 Collector JSON 零 `std:json` 自举（`packages/compiler/src/zx/modules/unreferenced/`）**：在 [unreferenced/](../../../packages/compiler/src/zx/modules/unreferenced/entry.rx) 扩展 `CollectorJson` 与轻量递归下降 `json_cursor/` + `parse_json.zx` 解析合并路径（保留摘要模式、`test` 夹具过滤、路径映射与 Unicode `\uXXXX` 代理对解码），`unreferenced.zig` 净删 `135L` 且 `stage1` 体积回落至 `12.84MB`。
- **Ref 初始化导入与能力类型自举（`ref_init_imports/`）**：在 [ref_init_imports/](../../../packages/compiler/src/rx/analysis/store/ref_init_imports/run.rx) 复用 `app_state/imports.rx` 完成命名/命名空间绑定及批量 capability 类型查找，经 `rx_analysis_facade` `RxRefInitImports` 统一服务 `compile_ref_init.zig` 与 `listeners.zig` 并物理 `git rm` `ref_init_imports.zig`（`-91L`）。
- **局部初始化纯度与 `useMemo` 范围检查自举（`local_ref_init/`）**：在 [local_ref_init/check.zx](../../../packages/compiler/src/rx/analysis/project/mixed/local_ref_init/check.zx) 接入 `execution_facade` `RxCheckLocalInit`（含带已访问集防环 BFS 递归 callee I/O 检测），迁移 `local_refs.zig` 与 `local_states.zig`（删除 `isMemoValImpure`/`hasImpureRange`）并物理 `git rm` `local_ref_init.zig`（`-43L`）。
- **Diff**: `总 Zig 净删行 -206`（`+162/-368`，删 `ref_init_imports.zig`/`local_ref_init.zig`、`unreferenced.zig -135L`），`单文件最大 Zig 净增 +40`（`compile_ref_init.zig`），`seed Zig 净变 +0`；同步纳入 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) 优先级更新，零 `--serve` 或 worktree 残留。
