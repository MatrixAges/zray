# Wave 322：`genz` `tasks/parallel/execute/pending` RX `<Switch>` 迁移与 Part C1.4 收口

## 1. 目标与边界

- **前置依赖**：Wave 315–321 已完成 `genz`/`compiler` 全部 8 个顶层门面（385 文件）、`compiler` 内部分派（32 文件）及 `genz` 7 簇内部分派（70 文件，累计删除 487 个胶水文件）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C1.4 最后一批，迁移 `packages/genz/src/analysis/tasks/parallel/execute/pending/` 全目录（`kind.zx` + `make_*`/`unwrap_*`/`get_*`），审计全仓剩余单体 helper 并关闭 `docs/todos_self_hosted.md` 第 153 行 `Part C1.4` 勾选 `[x]`。
- **范围约束**：保持外部 Zig ABI 100% 不变；`PROD_ZIG NET=0`；复用 `w314-stage3` 引导器执行 Tier 1 全量快验；嵌套文本切片（`u8[][]` / `u8[]?[]`）仅做浅拼接 `empty.concat(xs).value`，绝不深 `copy(...)`。

## 2. 改动明细（`packages/` 共 54 个文件，`+510/-1,039` 行，物理删除 **30** 个胶水文件，`PROD_ZIG NET=0`）

1. **`tasks/parallel/execute/pending/` 全目录收口与物理删除（30 个胶水文件）**：
    - 在 `expressions/evaluate/conditional_run.rx`、`expressions/evaluate/operator_result.rx`、`tasks/parallel/execute/{branch,loop/run,map/run,match_run,object_run,scope/run,string_append/run,task_run,run}.rx` 与 `value_run.zx` 中，以标签联合 RX `<Switch on={$in.resume.state.pending}>`、`$in.resume.state.pending.<Variant>` 流敏感载荷访问及 `PendingState.<Variant>(...)` 构造直接替代 `pending/{kind,make_*,unwrap_*,get_*}`，物理 `git rm -r packages/genz/src/analysis/tasks/parallel/execute/pending`（删除全部 30 个胶水文件）。
    - 在第 1 步（子阶段调用方）与第 2 步（`run.rx` 主分派）拆胶水后，依次精准消解暴露出的 8 个底层可变叶片所有权冲突：
        - 第 1 步 3 处纯标量切片：`match/evaluation/advance.zx`（`copy(cursor.values)`）、`object_update/emit/boxed_step.zx`（`copy(progress.values)`/`copy(progress.spans)`）、`object_update/emit/selected_step.zx`（`copy(cursor.selected_values)`）。
        - 第 2 步 5 个被调分支：
            - `expressions/tagged_union/resume.zx`：`arm_values`/`arm_results` 做标量 `copy(...)`，嵌套文本切片 `arm_captures`（`u8[]?[]`）改以空切片 `empty_captures.concat(...).value` 浅合并；
            - `tasks/parallel/execute/record_branch.zx`：嵌套文本切片 `branch.futures`（`u8[][]`）改以空切片 `empty_futures.concat(branch.futures).value.push(name).value` 浅合并，`branch.sequence.parts` 做标量 `copy(...)`；
            - `collections/workflow/append_spans.zx`：循环入口对 `before.parts` 做标量 `copy(...)`，同时消除 `collection` 与 `update` 两条路径的级联冲突；
            - `value/call/argument/materialize/{advance_observation,append_field,append_tuple_item,evaluation,join_call,object_spans}.zx`：对纯标量切片（`u64[]` / `u32[]` / `StatementSpan[]`）显式 `copy(...)`。
2. **Part C1.4 终局审计汇总（Wave 315–322 累计物理删除 517 个胶水文件）**：
    - Wave 315–318 顶层门面合计删除 **385** 个胶水文件；Wave 319–322 内部分派合计删除 **132** 个胶水文件，全仓累计删除 **517** 个 `facade`/`dispatch` 胶水文件。
    - 审计确认：其余 `wrap_*`/`unwrap_*`/`tag.zx` 均为领域辅助函数（指针/AST 节点/字符串追加/缓存编码/消息封装），仅 `statements/traversal/execute/request/unwrap_{walk,walk_receipt,start}.zx` 作为可变 `ScheduleWalk` 所有权转移边界刻意保留（待后续 `uniqueness/slots` 支持 `TaggedUnion` 转移后再清除）。`docs/todos_self_hosted.md` `Part C1.4` 正式勾选 `[x]`。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w322-stage1`）      | `scripts/smoke_stage1.py --bin w322-stage1`                                                                                     | **`wall=11.12s` / `max_rss=247MB` / `bin=11.38MB`**（`infer 4699ms / emit 4015ms / write 276ms`，`9342` 模块，`STAGE1_SMOKE=PASS`）                       |
| 6 清单所有权审计（`w322-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w322-stage1`） | `scripts/report_unreferenced.py --bin w322-stage1`                                                                              | **`manifests=7 files=0 exports=0`**（`reachable=11943/11998`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
