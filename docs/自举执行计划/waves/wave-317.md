# Wave 317：`rx/analysis/{facade,execution_facade}` 标签联合 RX `<Switch>` 迁移（Part C1.4 第 3 批）

## 1. 目标与边界

- **前置依赖**：Wave 315–316 已完成 `genz/src/analysis/facade/`、`backends/{facade,execution_facade}/` 与 `zx/frontend/facade/`（共删除 166 个胶水文件）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C1.4 第 3 批，迁移 `packages/compiler/src/rx/analysis/facade/` 与 `packages/compiler/src/rx/analysis/execution_facade/` 全部门面分派。
- **范围约束**：保持对外 Zig `Request` / `Response` ABI 100% 不变（保留两处 `Response.Empty(bool)`）；`PROD_ZIG NET=0`；复用 `w314-stage3` 引导器执行 Tier 1 全量快验。

## 2. 改动明细（`packages/` 共 139 个文件，`+501/-2,584` 行，物理删除 **124** 个胶水文件，`PROD_ZIG NET=0`）

1. **`packages/compiler/src/rx/analysis/facade/`（试点先验 + `argument_tables.zx` 所有权修正）**：
    - 重写 `facade.rx` 为单一穷举 `<Switch on={$in}>`，覆盖全部 27 个 `Facade.Request.<Variant>` 直调分支（保留 `RxNamedRecord` 的 `{ value: $ctx.record }` 包装与原有 `fn`/`module` 边界）。
    - 移除 `model.zx` 中冗余 `export { ... } from "./model_types"` 重导出与 `export enum Op`（保留 `Response.Empty(bool)`），移除 `model_types.zx` 中未再使用的 `RxNamedRecordOutput`；物理 `git rm` `group.zx`、`dispatch_{project,program,inference}.rx` 与 `tagged/` 共 **60** 个胶水文件。
    - 修复拆除 `unwrap_rx_capture_argument.zx` 后暴露的 1 处 `borrowed_input` 冲突：`packages/compiler/src/rx/analysis/program/capture/argument_tables.zx` 将原地修改的 `names.splice(0, symbols.types.length, []).part` 替换为零拷贝非可变切片 `names.slice(0, count)`。
2. **`packages/compiler/src/rx/analysis/execution_facade/`（扩面 + 6 处调用方所有权显式化）**：
    - 重写 `facade.rx` 为单一穷举 `<Switch on={$in}>`，覆盖全部 31 个 `Facade.Request.<Variant>` 分支（保留 `RxOpenMixedState` 与 `RxCompileMixedZx` 的 `{ value: ... }` 包装）。
    - 移除 `model.zx` 中冗余 `export enum Operation` 与 `mixed.zx` 中未使用的 `RxOpenMixedStateOutput` / `RxCompileMixedZxOutput`（保留 `response.zx` 中 `Response.Empty(bool)`），物理 `git rm` `tagged/` 全部 **64** 个胶水文件。
    - 修复拆除 `unwrap_*` 后暴露的 6 处 `borrowed_input` 冲突（全部经纯标量 `copy(...)` 或浅层 `Frame[]` 切片构造，严守不深拷贝 `BorrowingText`）：
        - `rx/analysis/task_captures/mark.zx`：`loop({ ...in, marked: copy(in.marked) }, ...)`；
        - `rx/dependency_graph/registration/register.zx`：`buckets: copy(buckets)`；
        - `rx/analysis/project/flow/traversal/{move.zx,descend.zx,cases/save_coverage.zx}`：以浅拷贝 `empty_frames.concat(...).value` 与 `frames.slice(0, frames.length - 1)` 取代对 `in` 借用 `frames` 的直接 `.pop()`/`.push()`/`.with()`；
        - `rx/analysis/project/mixed/callees/bind.zx`：`const base_ids = copy(cursor.ids)`；
        - `rx/analysis/project/mixed/cutoff/pair_surface.zx`：`type_map: copy(in.type_map)`；
        - `rx/analysis/project/mixed/relocate/window.zx`：`type_map: copy(in.type_map)`、`func_map: copy(in.func_map)`、`interface_changed: copy(in.interface_changed)`。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w317-stage1`）      | `scripts/smoke_stage1.py --bin w317-stage1`                                                                                     | **`wall=10.75s` / `max_rss=247MB` / `bin=11.41MB`**（`infer 4766ms / emit 4002ms / write 277ms`，`9568` 模块，`STAGE1_SMOKE=PASS`）                       |
| 6 清单所有权审计（`w317-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w317-stage1`） | `scripts/report_unreferenced.py --bin w317-stage1`                                                                              | **`manifests=7 files=0 exports=0`**（`reachable=12169/12224`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
