# Wave 329：Part C3-c (2/2) `genz`/`compiler` 纯线性查找 `loop` 全量清零与 C1–C3 存量迁移收口

## 1. 目标与边界

- **前置依赖**：Wave 328 已上线 `linear_search.zx`/`search_cond.zx` 语义规则并清零 `pkgs`/`core`/`lint`/`cli` 全部 `linear_search` 命中。本波先试点迁移 `packages/genz/src`（`15` 文件 `19` 处）并复验后再扩面清零 `packages/compiler/src`（`28` 文件 `30` 处），实现全仓 6 大工作区清单 `linear_search`、`narrow_append` 与 `byte_magic` 全面归零，并勾选 `todos_self_hosted.md` 第 154 行与方案 §7 C1–C3 验收框。
- **范围约束**：严格不动 `.zig` 生产源码（`PROD_ZIG NET=0`）；复用 `w314-stage3` 执行 Tier 1 快验。

## 2. 改动明细（`packages/` 共 `43` 个文件，`+217/-793`，`PROD_ZIG NET=0`）

1. **`packages/genz/src`（试点 `15` 文件 `19` 处 -> `0`）**：
    - `analysis/{aggregate/operands/filter_trivial,arena_runtime/program_needs_arena,gateway/routing/subtree,invocation/allocator_view,map_runtime/program_has_maps,store/begin/select_slot,types/cache/publish_shared}.zx` 迁至 `.includes`/`.indexOf`/`.some`。
    - `analysis/loop_copy/{aliases_related,find_subsequent_ref,subsequent_witness}.zx` 与 `analysis/string_append/{collect_sites,validate_accesses}.zx` 及 `analysis/uniqueness/{flow/initial/row,function/plan/buffer_eligible,program/contains_index}.zx` 同步迁至 `.includes`/`.some`。
2. **`packages/compiler/src`（扩面 `28` 文件 `30` 处 -> `0`）**：
    - `backends/zig/{output/inventory/contains_target,partition/demand/contains,store_initializers/selection/needed}.zx`（双层嵌套查找合并为 `groups.some(entries => entries.includes(target))`）与 `inputs/generation/request/{interface_fact,interface_facts}.zx`（提取只读借用辅助 `findFact(facts, key)` 隔离循环状态推进借用，保持零额外复制）。
    - `rx/analysis/`（`expression_scope/mentioned.zx` 提取 `overlapsFact`、`inference/{bindings/uses,construction/collect_keys,expr/active_variant,scalar/default,scope/rooted,selection/needs_registration,watchlist/next}.zx`、`project/{entry/lookup,input_defaults/seen_root}.zx`、`selection/previous.zx`、`store/access/{reads,setter}.zx`、`rx/schema/structure/position.zx`）。
    - `verification/execution/engine/pool/lookup_call.zx`（提取 `sameCallEntry(req, entry)` 私有函数并切为 `.find`）、`zx/analysis/{analyzer/expressions/traversal/matching/union_pattern,expression_program/facts/path,semantic/resolving/publication/lookup}.zx`、`zx/frontend/{parser/program/local_span,syntax/program/order/reorder_privates}.zx`、`zx/ir/canonical/scopes/has_task.zx` 与 `zx/modules/{forward_entry/recursive,semantic_cache/fingerprint/compiled_context}.zx`（`compiled_context.zx` 提取 `entryBefore` 并用 `.findIndex(...) ?? state.entries.length` 保持有序插入位置语义）。
3. **收口勾选**：
    - 勾选 [终局自举任务清单](../../todos_self_hosted.md) 第 154 行 `[x]` 与 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §7 第 222–225 行 `[x]`（保留第 226 行 `Part D` 待 Wave 330 收口）。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                                                     | 实测结果                                                                                                                                                      |
| :-------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Stage1 冒烟（`w329-stage1`）      | `scripts/smoke_stage1.py --bin w329-stage1`                                                                                                                     | **`wall=10.29s` / `max_rss=246MB` / `bin=11.46MB`**（`infer 4742ms / emit 4075ms / write 285ms`，`9347` 模块，`STAGE1_SMOKE=PASS`）                           |
| 6 清单普查复核 + 所有权审计       | 重建 `cli`/`pkgs` 后跑 `w329-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`                                                                | **6/6 清单全部 `linear_search=0`、`narrow_append=0`、`byte_magic=0` 且 `[ownership-audit] total=0`**（`execution`, `host`, `io`, `main`, `cli`, `pkgs` 全零） |
| 7 清单未引用检查（`w329-stage1`） | `scripts/report_unreferenced.py --bin w329-stage1 --fail-on-findings`                                                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11948/12003`）                                                                                                |
| 编译器 / CLI / Pkgs / Lint / Node | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build、6 包 `zxc lint --max-lines 2000` | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · `PKGS_BUILD=PASS` · `LINT_6_PKGS=0 errors`**                                                                     |
| `packages/test` 全套回归          | `test-arena`（`ReleaseSafe`）+ `test-verification` + Batch B（13 套）+ Batch C（12 套，`ReleaseSmall`）                                                         | **全部 26 套干净套件全绿（`BATCH_B_DONE` + `BATCH_C_DONE`）**                                                                                                 |
| 仓规与硬门禁审计                  | `test_repo_rules`（`26/26 OK`）+ `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve`                       | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**                                                                                                             |
