# Wave 316：`backends/{facade,execution_facade}` 与 `zx/frontend/facade` 标签联合 RX `<Switch>` 迁移（Part C1.4 第 2 批）

## 1. 目标与边界

- **前置依赖**：Wave 315 完成 `packages/genz/src/analysis/facade/`（83 个胶水文件清理）并基于 `w314-stage3` 验收收口。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C1.4 第 2 批，迁移 `packages/compiler/src/backends/{facade,execution_facade}/` 与 `packages/compiler/src/zx/frontend/facade/` 全部 6 个门面 RX 模块。
- **范围约束**：保持对外 Zig `Request` / `Response` ABI 100% 不变（包括保留 `zx/frontend/facade/model.zx` 中 `Response.Empty(bool)`）；`PROD_ZIG NET=0`；复用 `w314-stage3` 引导器运行 Tier 1 快验。

## 2. 改动明细（`packages/` 共 92 个文件，`+320/-1,610` 行，`PROD_ZIG NET=0`）

1. **`packages/compiler/src/backends/facade/`（试点先验 + `regular_calls/scan.zx` 所有权显式化）**：
    - 重写 `facade.rx` 为 `<Switch on={$in}>` 分派 `$in.Inputs` / `$in.Cache` / `$in.Library` / `$in.Emission` 至对应子分派器。
    - 移除 `group.zx` 中冗余 `export enum Group`，物理 `git rm` `tagged/` 全部 **9** 个胶水文件。
    - 修复因拆除 `unwrap_emission.zx` 而暴露的 1 处 `borrowed_input` 冲突：`packages/compiler/src/backends/zig/regular_calls/scan.zx:38` 对纯标量 `bool[]` `in.group_has_call` 补全 `copy(in.group_has_call)`。
2. **`packages/compiler/src/backends/execution_facade/`**：
    - 重写 `facade.rx` 与 3 个窄子分派器 `dispatch_gateway.rx` / `dispatch_hardware.rx` / `dispatch_output.rx` 为 `<Switch on={$in}>` + `$in.<Variant>` + `Model.Response.<Variant>(...)`（保留 `RenderVerilog`、`BootstrapTree` 与 `TypeShards*` 的 `{ value: ... }` 包装及子分派器 `<Default>` 返回 `Model.Response.ValidateHardwareGraph(false)`）。
    - 物理 `git rm` `group.zx` 与 `tagged/` 全部 **36** 个胶水文件。
3. **`packages/compiler/src/zx/frontend/facade/`**：
    - 重写 `facade.rx` 覆盖全部 18 项 `Facade.Request.<Variant>` 直调分支（严格保留原 `fn=` 与 `module=` 边界及 `$ctx.<basename>`）。
    - 移除 `model.zx` 中冗余 `export enum Operation`（保留 `Response.Empty(bool)`），物理 `git rm` `tagged/` 全部 **38** 个胶水文件。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w316-stage1`）      | `scripts/smoke_stage1.py --bin w316-stage1`                                                                                     | **`wall=10.69s` / `max_rss=248MB` / `bin=11.41MB`**（`infer 4816ms / emit 4021ms / write 263ms`，`STAGE1_SMOKE=PASS`）                                    |
| 6 清单所有权审计（`w316-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w316-stage1`） | `scripts/report_unreferenced.py --bin w316-stage1 --fail-on-findings`                                                           | **`manifests=7 files=0 exports=0`**（`reachable=12293/12348`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
