# Wave 320：`genz` 模块工作流、迭代应用与语句遍历内部分派 `<Switch>` 迁移（Part C1.4 第 6 批）

## 1. 目标与边界

- **前置依赖**：Wave 315–319 已完成 `genz/compiler` 全部 8 个顶层门面（385 文件）、`compiler` 最后两簇内部分派（32 文件）及 `genz` `scope/bindings` + `transform/execute`（17 文件，累计删除 434 个胶水文件）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C1.4 第 6 批，迁移 `packages/genz/src/analysis/` 内三簇内部分派：`module/workflow/execute/`、`iteration/result/apply/` 与 `statements/traversal/execute/`。
- **范围约束**：保持外部 Zig ABI 100% 不变；`PROD_ZIG NET=0`；复用 `w314-stage3` 引导器执行 Tier 1 全量快验；在 `statements/traversal/execute/run.rx` 的 3 处可变 `ScheduleWalk` 所有权转移入口暂时保留 `request/unwrap_{walk,walk_receipt,start}.zx`（待 `uniqueness/slots` 支持 `TaggedUnion` 变体所有权转移后再收口）。

## 2. 改动明细（`packages/` 共 62 个文件，`+454/-916` 行，物理删除 **33** 个胶水文件，`PROD_ZIG NET=0`）

1. **`packages/genz/src/analysis/module/workflow/execute/`（15 个胶水文件删除）**：
    - 重写 `entry_resume.rx`、`entry_public_resume.rx`、`entry.rx`、`entry_after_public.rx`、`public_entries.rx`、`public_state.rx`、`public_value.rx`、`requested_body.rx` 与 `requests.rx`，改为直接 `<Switch on={$in.resume.state.stage}>` 分派与直接 `Program.Stage.*` 变体构造/投影。
    - 移除 `entry_program.zx` 中冗余 `export enum Phase`，物理 `git rm` `entry_stage/`（14）与 `public_phase.zx`（1）。
2. **`packages/genz/src/analysis/iteration/result/apply/`（8 个胶水文件删除）**：
    - 重写 `project_resume.rx`（`<Switch on={$in.progress}>`）与 `resume.rx`（`<Switch on={$in.pending.stage}>`），移除 `model.zx` 中冗余 `ProgressKind` 与 `StageKind` 枚举（保留 `DispatchKind` 供下批与 `iteration/workflow/execute` 联动收口），物理 `git rm` `progress_kind.zx`、`stage_kind.zx` 与 6 个 `unwrap_*.zx`。
    - 在 `advance_transfer.zx`、`iteration/resources/projection_row.zx` 与 `iteration/transfer/history/append.zx` 对纯标量数组 (`u32[]`/`u64[]`) 补显式 `copy(...)` 消除新暴露的 `borrowed_input` 冲突。
3. **`packages/genz/src/analysis/statements/traversal/execute/`（10 个胶水文件删除）**：
    - 重写 `run.rx`（4 变体 `<Switch on={$in}>`，Case `FlatRows` 直取 `$in.FlatRows` 与 `Execution.ScopeStep.Receipt($in.FlatRows.receipt)`，Case `Walk`/`WalkReceipt`/`Start` 保留 `request/unwrap_{walk,walk_receipt,start}.zx` 完成可变 `ScheduleWalk` 所有权转移）、`execute_rows.rx`（`SchedulePause.Rows(...)`）、`emit_statement.rx`（`ScopeStep.Work(...)`）、`next_action.rx`（`<Switch on={$in.pause}>` 与 `SchedulePause.Work({ expression: $ctx.step.work })` / `Binding(...)`）、`next_statement.rx`（`<Switch on={$in.step}>`）、`flat_rows.rx`（`<Switch on={$ctx.scope.step}>`）与 `outcome/walk.zx`（内联 `ScopeStep` `match`），物理 `git rm` `request/{kind,unwrap_flat_rows}.zx`（2）、`schedule_pause/`（4）与 `scope_step/`（4）。
    - 重构 `init_state.zx`（改为 `[depth, selection_depth]` 直接构造并返回 `State`）及 `planned.rx` 消除 Case `Start` 假 `state -> context` 别名，并在 `save_statement.zx`（`copy(current.writes)`）与 `statements/emit/binding.zx`（`parts: copy(prepared.parts)`）消除新暴露的所有权冲突（避免在热点 `State.with(...)` 循环添加复制）。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w320-stage1`）      | `scripts/smoke_stage1.py --bin w320-stage1`                                                                                     | **`wall=10.67s` / `max_rss=245MB` / `bin=11.39MB`**（`infer 4684ms / emit 4000ms / write 278ms`，`9392` 模块，`STAGE1_SMOKE=PASS`）                       |
| 6 清单所有权审计（`w320-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w320-stage1`） | `scripts/report_unreferenced.py --bin w320-stage1`                                                                              | **`manifests=7 files=0 exports=0`**（`reachable=11993/12048`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
