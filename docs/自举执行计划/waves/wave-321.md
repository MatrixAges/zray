# Wave 321：`genz` `iteration/workflow/execute` 与 `iteration/result/apply` 嵌套 `<Switch>` 迁移（Part C1.4 第 7 批）

## 1. 目标与边界

- **前置依赖**：Wave 315–320 已完成 `genz`/`compiler` 全部 8 个顶层门面（385 文件）、`compiler` 内部分派（32 文件）及 `genz` 5 簇内部分派（50 文件，累计删除 467 个胶水文件）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C1.4 第 7 批，迁移 `packages/genz/src/analysis/iteration/result/apply/` 剩余 `DispatchKind` 与 `packages/genz/src/analysis/iteration/workflow/execute/`（`projection_delivery.rx`、`destination/`、`advance.rx`、`continuation/`）。
- **范围约束**：保持外部 Zig ABI 100% 不变；`PROD_ZIG NET=0`；复用 `w314-stage3` 引导器执行 Tier 1 全量快验。

## 2. 改动明细（`packages/` 共 39 个文件，`+464/-955` 行，物理删除 **20** 个胶水文件，`PROD_ZIG NET=0`）

1. **`iteration/result/apply/` + `projection_delivery.rx` + `destination/`（7 个胶水文件删除）**：
    - 移除 `iteration/result/apply/model.zx` 中 `DispatchKind` 枚举并物理 `git rm` `dispatch_kind.zx`、`unwrap_work.zx` 与 `unwrap_applied.zx`。
    - 重写 `iteration/workflow/execute/projection_delivery.rx` 为 `<Switch on={$in.result}>` + 嵌套 `<Switch on={$in.destination}>`，直接访问 `$in.result.Work` / `$in.result.Applied` 与 `$in.destination.{Guard,Finish,Skipped}`；移除 `flow_model.zx` 中 `DestinationKind` 枚举，收窄 `destination/unwrap_{guard,finish,skipped}.zx` 为非可选直收（物理 `git rm` `destination/kind.zx` 与 `destination/extract/{guard,finish,skipped}.zx`）。
    - 在 `iteration/workflow/execute/append_spans.zx` 进入循环前对纯标量切片 `before.parts` 补 1 处 `copy(before.parts)`，一键清零 `finish_ready` → `$ctx.unwrap_finish.assembly` → `advance`/`run`/`tasks/parallel/execute` 级联出的 10 处所有权冲突。
2. **`advance.rx` + `continuation/`（13 个胶水文件删除）**：
    - 重写 `iteration/workflow/execute/advance.rx` 为外层 6 变体 `<Switch on={$in.continuation}>` 嵌套 `Guard` / `Body` / `Emit` / `Exit` 二层 `<Switch>`；在 `Exit.Projection` 分支直接消费 `$in.continuation.Exit.Projection.{pending,destination}`（省去 `unwrap_exit_projection.zx`），并将剩余 11 个 `continuation/unwrap_*.zx` 收窄为直接接收已收窄状态的非可选函数（省去全部 `isNotNull` 判空），物理 `git rm` `continuation/extract/`（11）、`continuation/tag.zx`（1）与 `continuation/unwrap_exit_projection.zx`（1）。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w321-stage1`）      | `scripts/smoke_stage1.py --bin w321-stage1`                                                                                     | **`wall=10.80s` / `max_rss=247MB` / `bin=11.38MB`**（`infer 4700ms / emit 4050ms / write 278ms`，`9372` 模块，`STAGE1_SMOKE=PASS`）                       |
| 6 清单所有权审计（`w321-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w321-stage1`） | `scripts/report_unreferenced.py --bin w321-stage1`                                                                              | **`manifests=7 files=0 exports=0`**（`reachable=11973/12028`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
