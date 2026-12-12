# Wave 318：`zx/modules/{facade,execution_facade}` 标签联合 RX `<Switch>` 迁移（Part C1.4 第 4 批）

## 1. 目标与边界

- **前置依赖**：Wave 315–317 已完成 `genz/src/analysis/facade/`、`backends/{facade,execution_facade}/`、`zx/frontend/facade/` 与 `rx/analysis/{facade,execution_facade}/`（共删除 290 个胶水文件）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C1.4 第 4 批，完成顶层编译器门面最后两处（`packages/compiler/src/zx/modules/facade/` 与 `packages/compiler/src/zx/modules/execution_facade/`）向 RX `<Switch on={$in}>` 迁移。
- **范围约束**：保持对外 Zig `Request` / `Response` ABI 100% 不变；`PROD_ZIG NET=0`；复用 `w314-stage3` 引导器执行 Tier 1 全量快验。

## 2. 改动明细（`packages/` 共 102 个文件，`+419/-1,874` 行，物理删除 **95** 个胶水文件，`PROD_ZIG NET=0`）

1. **`packages/compiler/src/zx/modules/facade/`（试点先验 + 2 处暴露的所有权冲突修复）**：
    - 重写 `facade.rx` 为单一穷举 `<Switch on={$in}>`，直接覆盖全部 28 个 `Facade.Request.<Variant>` 直调分支。
    - 移除 `group.zx` 中冗余 `export enum Group`（保留全部 28 项 `*Response` 类型定义），物理 `git rm` `tagged/` 全部 **58** 个胶水文件。
    - 修复拆除 `unwrap_*` 后暴露的 2 处 `borrowed_input` 冲突：
        - `ArtifactBinding` 分支：`packages/compiler/src/zx/modules/link/artifact/extend_linked.zx` 对纯标量列 `files`/`input_types`/`output_types`/`ownership` 显式 `copy(...)`；`extend_native_base.zx` 对外层切片执行浅拷贝，避免深拷贝字符串指针；
        - `ArtifactDelivery` 分支：`packages/compiler/src/zx/analysis/semantic/types/nominal/append_origins.zx` 对 `ids`/`kinds` 使用标量 `copy(...)`、对 `owners`/`members` 使用浅层 `empty_strings.concat(...).value` 构造可独占推进状态。
2. **`packages/compiler/src/zx/modules/execution_facade/`（扩面 + `project/execution/walk.zx` 所有权显式化）**：
    - 重写 `facade.rx` 为单一穷举 `<Switch on={$in}>`，内联覆盖全部 14 个 `Facade.Request.<Variant>` 分支（保留 `SourceSurface` 的 `{ value: $ctx.publish }` 包装与原有 `fn`/`module` 边界）。
    - 物理 `git rm` `group.zx`、`dispatch_{project,execution,modules}.rx` 与 `tagged/` 共 **37** 个胶水文件。
    - 修复拆除 `unwrap_project_execute_load.zx` 后暴露的 1 处 `borrowed_input` 冲突：`packages/compiler/src/zx/modules/project/execution/walk.zx` 将 `parents.pop().value` 替换为零拷贝 `parents.slice(0, parents.length - 1)`，并对标量 `u64[]` 的 `parents.push(first - 1).value` 使用显式 `copy(parents)`。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w318-stage1`）      | `scripts/smoke_stage1.py --bin w318-stage1`                                                                                     | **`wall=10.87s` / `max_rss=246MB` / `bin=11.39MB`**（`infer 4719ms / emit 4018ms / write 286ms`，`9473` 模块，`STAGE1_SMOKE=PASS`）                       |
| 6 清单所有权审计（`w318-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w318-stage1`） | `scripts/report_unreferenced.py --bin w318-stage1`                                                                              | **`manifests=7 files=0 exports=0`**（`reachable=12074/12129`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
